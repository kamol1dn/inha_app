import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inha_app/core/credentials.dart';
import 'package:inha_app/core/session.dart';
import 'package:inha_app/models/models.dart';
import 'package:inha_app/services/eclass/eclass_client.dart';

String fixture(String name) => File('test/fixtures/$name').readAsStringSync();

final eclass = Uri.parse('https://eclass.inha.ac.kr/');

class FakeSessions implements Sessions {
  FakeSessions(this.dio);
  final Dio dio;

  @override
  Dio client(Service s) => dio;
  @override
  Future<void> init() async {}
  @override
  Future<void> reset(Service s) async {}
}

class FakeCredentials implements CredentialStore {
  FakeCredentials(this.saved);
  Credentials? saved;

  @override
  Future<Credentials?> read(Service s) async => saved;
  @override
  Future<void> write(Service s, Credentials c) async {
    saved = c;
    refused.remove(s);
  }

  @override
  Future<void> clear(Service s) async => saved = null;

  /// The last login refused, by service, as the real store remembers it.
  final refused = <Service, Credentials>{};
  @override
  Future<void> markRefused(Service s, Credentials c) async => refused[s] = c;
  @override
  Future<bool> isRefused(Service s, Credentials c) async =>
      refused[s]?.username == c.username && refused[s]?.password == c.password;
}

/// A tiny eClass behind Dio: one live session cookie at a time, the login
/// form (Moodle's 303 → testsession → 303 dance), and fixture pages.
class FakeEclass implements HttpClientAdapter {
  FakeEclass(this.pages);

  /// "path?query" → HTML served to a logged-in client.
  final Map<String, String> pages;

  /// "path?query" → HTML served to a logged-out client instead of the login
  /// redirect, like eClass's calendar, which renders (empty) for guests.
  final Map<String, String> guestPages = {};
  String username = 'student';
  String password = 'secret';
  String? liveSession;
  int _issued = 0;

  /// Every request as "METHOD path?query".
  final log = <String>[];
  final loginForms = <Map<String, String>>[];
  final loginContentTypes = <String?>[];
  final loginFollowRedirects = <bool>[];

  int get loginCount => loginForms.length;

  /// "path?query" → a page whose answer waits until the completer completes.
  final holds = <String, Completer<void>>{};

  /// Runs once a good login is accepted, before eClass answers it.
  Future<void> Function()? beforeLoginAnswers;

  /// How many of the next logins eClass takes but loses at testsession.
  int loseNextSessions = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = o.uri;
    final target = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
    log.add('${o.method} $target');
    final cookies = (o.headers['cookie'] as String?) ?? '';
    final loggedIn = liveSession != null && cookies.contains('MoodleSession=$liveSession');

    if (o.method == 'POST' && uri.path == '/login/index.php') {
      final raw = requestStream == null
          ? ''
          : utf8.decode(await requestStream.expand((b) => b).toList());
      final form = Uri.splitQueryString(raw);
      loginForms.add(form);
      loginContentTypes.add(o.contentType);
      loginFollowRedirects.add(o.followRedirects);
      if (form['username'] == username && form['password'] == password) {
        liveSession = 'sess${++_issued}';
        final session = liveSession;
        await beforeLoginAnswers?.call();
        return _redirect('/login/index.php?testsession=1',
            setCookie: 'MoodleSession=$session; path=/; HttpOnly');
      }
      // eClass's alternate login page, with the reason.
      return _redirect('https://eclass.inha.ac.kr/login.php?errorcode=3');
    }

    if (uri.path == '/login/index.php' && uri.queryParameters.containsKey('testsession')) {
      if (loseNextSessions > 0) {
        loseNextSessions--;
        liveSession = null;
      }
      return liveSession != null && cookies.contains('MoodleSession=$liveSession')
          ? _redirect('https://eclass.inha.ac.kr/')
          : _redirect('https://eclass.inha.ac.kr/login.php?errorcode=1'); // "cookies are not enabled"
    }

    if (uri.path == '/login.php') return _html(fixture('eclass_login.html'));

    final hold = holds[target];
    if (hold != null) {
      await hold.future;
      log.add('answered $target');
    }

    if (!loggedIn && guestPages.containsKey(target)) return _html(guestPages[target]!);

    if (!loggedIn) {
      // What dart:io hands back after following eClass's redirect to login.
      // Like eClass, a request with a dead session gets a new guest session.
      return _html(fixture('eclass_login.html'), setCookie: 'MoodleSession=guest${++_issued}; path=/; HttpOnly')
        ..redirects = [RedirectRecord(303, 'GET', eclass.resolve('/login/index.php'))];
    }

    final page = pages[target];
    return page == null ? _html('<h1>Not found</h1>', status: 404) : _html(page);
  }

  ResponseBody _html(String html, {int status = 200, String? setCookie}) => ResponseBody.fromString(
        html,
        status,
        headers: {
          'content-type': ['text/html; charset=utf-8'],
          if (setCookie != null) 'set-cookie': [setCookie],
        },
      );

  ResponseBody _redirect(String location, {String? setCookie}) => ResponseBody.fromString(
        '',
        303,
        isRedirect: true,
        headers: {
          'location': [location],
          if (setCookie != null) 'set-cookie': [setCookie],
        },
      );

  @override
  void close({bool force = false}) {}
}

void main() {
  late FakeEclass server;
  late CookieJar jar;
  late FakeCredentials creds;
  late EclassClient client;

  const multimedia = Course(id: 2622, name: 'Multimedia Computing', code: 'SOC4020');
  const lecture = Course(id: 2592, name: 'Distinguished Lecture in Social Science and Art', code: 'NTS4070');

  setUp(() {
    server = FakeEclass({
      '/': fixture('eclass_dashboard.html'),
      '/calendar/view.php?view=upcoming': fixture('eclass_upcoming.html'),
      '/local/ubattendance/my_status.php?id=2622': fixture('eclass_attendance_2622.html'),
      '/report/ubcompletion/user_progress.php?id=2592': fixture('eclass_progress_2592.html'),
      '/report/ubcompletion/user_progress.php?id=2635': fixture('eclass_progress_2635.html'),
    });
    jar = CookieJar();
    final dio = Dio(BaseOptions(
      followRedirects: true,
      validateStatus: (code) => code != null && code < 500,
    ))
      ..httpClientAdapter = server
      ..interceptors.add(CookieManager(jar));
    creds = FakeCredentials(const Credentials('student', 'secret'));
    client = EclassClient(FakeSessions(dio), creds);
  });

  /// Pretend an earlier run left a valid session cookie in the jar.
  Future<void> alreadyLoggedIn() async {
    server.liveSession = 'sess0';
    await jar.saveFromResponse(eclass, [Cookie('MoodleSession', 'sess0')]);
  }

  group('logged in', () {
    setUp(alreadyLoggedIn);

    test('courses() fetches the dashboard without logging in', () async {
      final courses = await client.courses();
      expect(courses, hasLength(6));
      expect(courses.singleWhere((c) => c.id == 2622).name, 'Multimedia Computing');
      expect(server.loginCount, 0);
      expect(server.log, ['GET /']);
    });

    test('upcoming() parses the calendar', () async {
      final events = await client.upcoming();
      expect(events, hasLength(10));
      expect(server.log, ['GET /calendar/view.php?view=upcoming']);
    });

    const course = Course(id: 2626, name: 'Artificial Intelligence', code: 'SOC4040');

    test('courseGrades() reads the grades page when the course has one', () async {
      server.pages['/grade/report/user/index.php?id=2626'] = fixture('eclass_grades.html');
      final g = await client.courseGrades(course);
      expect((g.source, g.percent, g.course.id), (GradeSource.gradebook, 28.5, 2626));
      expect(server.log, ['GET /grade/report/user/index.php?id=2626']);
    });

    test('courseGrades() falls back on the assignment and quiz lists when it is closed', () async {
      server.pages['/mod/assign/index.php?id=2626'] = fixture('eclass_assign_index.html');
      server.pages['/mod/quiz/index.php?id=2626'] = fixture('eclass_quiz_index.html');
      server.pages['/mod/assign/view.php?id=9001'] = '<body id="page-mod-assign-view"><a href="/login/logout.php">x</a>'
          '<div class="feedback"><table><tr><td>Grade</td><td>85.00 / 100.00</td></tr></table></div></body>';
      final g = await client.courseGrades(course);
      expect(g.source, GradeSource.activities);
      expect(g.items.map((i) => i.name), ['Assignment 1', 'Assignment 2', 'Quiz 1', 'Quiz 2']);
      expect(g.items.first.score, '85 / 100'); // the maximum from the assignment's own page
      expect(server.log.where((l) => l.contains('view.php')), ['GET /mod/assign/view.php?id=9001']); // marked only
    });

    test('courseGrades() keeps a mark when its assignment page fails', () async {
      server.pages['/mod/assign/index.php?id=2626'] = fixture('eclass_assign_index.html');
      final g = await client.courseGrades(course);
      expect(g.items.first.score, '85');
    });

    test('courseGrades() with nothing anywhere is an empty answer, not an error', () async {
      final g = await client.courseGrades(course);
      expect(g.source, GradeSource.none);
      expect(g.items, isEmpty);
    });

    test('ensureLoggedIn() does nothing when the session is alive', () async {
      await client.ensureLoggedIn();
      expect(server.loginCount, 0);
    });

    test('attendance() combines both pages; a 404 part is just empty', () async {
      final mm = await client.attendance(multimedia);
      expect(mm.course.id, 2622);
      expect(mm.classes, hasLength(13));
      expect(mm.count(AttendanceMark.present), 11);
      expect(mm.count(AttendanceMark.absent), 2);
      expect(mm.vods, isEmpty); // progress page 404s in the fake

      final dl = await client.attendance(lecture);
      expect(dl.classes, isEmpty); // attendance page 404s in the fake
      expect(dl.vods, hasLength(12));

      expect(server.log, containsAll([
        'GET /local/ubattendance/my_status.php?id=2622',
        'GET /report/ubcompletion/user_progress.php?id=2622',
        'GET /local/ubattendance/my_status.php?id=2592',
        'GET /report/ubcompletion/user_progress.php?id=2592',
      ]));
    });

    test('attendance() with VODs that are not progress-managed gives no VODs', () async {
      const blockchain = Course(id: 2635, name: 'Blockchain Basics and Platforms', code: 'SOC4190');
      final bc = await client.attendance(blockchain);
      expect(bc.vods, isEmpty);
      expect(bc.classes, isEmpty);
    });

    test('a non-optional page that 404s is an error, not an empty list', () async {
      server.pages.remove('/calendar/view.php?view=upcoming');
      await expectLater(client.upcoming(), throwsA(isA<DioException>()));
    });
  });

  group('guest page', () {
    test('a page that renders for guests, without the logout link, still logs in first', () async {
      server.guestPages['/calendar/view.php?view=upcoming'] =
          '<html><body id="page-calendar-view"><div class="calendar_event_upcoming"></div>'
          '<a href="https://eclass.inha.ac.kr/login/index.php">Log in</a></body></html>';
      final events = await client.upcoming();
      expect(events, hasLength(10));
      expect(server.loginCount, 1);
    });

    test('with no saved login it is LoginRequired, not an empty list', () async {
      server.guestPages['/calendar/view.php?view=upcoming'] = '<html><body></body></html>';
      creds.saved = null;
      await expectLater(client.upcoming(), throwsA(isA<LoginRequired>()));
    });
  });

  group('session expired', () {
    setUp(() async {
      await alreadyLoggedIn();
      server.liveSession = 'sess-the-server-forgot';
    });

    test('logs in once with the form and retries the fetch', () async {
      final events = await client.upcoming();

      expect(events, hasLength(10));
      expect(server.loginCount, 1);
      expect(server.loginForms.single, {'username': 'student', 'password': 'secret'});
      expect(server.loginContentTypes.single, startsWith(Headers.formUrlEncodedContentType));
      expect(server.loginFollowRedirects.single, isFalse);
      expect(server.log, [
        'GET /calendar/view.php?view=upcoming', // → login page
        'POST /login/index.php', // → 303 + Set-Cookie
        'GET /login/index.php?testsession=1', // → 303
        'GET /',
        'GET /calendar/view.php?view=upcoming', // retry
      ]);
    });

    test('keeps the new session cookie for later requests', () async {
      await client.courses();
      server.log.clear();
      await client.upcoming();
      expect(server.loginCount, 1);
      expect(server.log, ['GET /calendar/view.php?view=upcoming']);
    });

    test('attendance() fetches both pages in parallel but logs in only once', () async {
      final mm = await client.attendance(multimedia);
      expect(mm.classes, hasLength(13));
      expect(server.loginCount, 1);
    });

    test('ensureLoggedIn() logs in', () async {
      await client.ensureLoggedIn();
      expect(server.loginCount, 1);
      expect(server.liveSession, startsWith('sess'));
    });

    // eClass gives every request with a dead session a new guest cookie. One
    // landing mid-login replaced the login's cookie, the testsession check
    // failed, and a right password was remembered as refused.
    test('a login waits for the requests already sent, so their guest cookies cannot replace its own', () async {
      final calendar = server.holds['/calendar/view.php?view=upcoming'] = Completer<void>();
      final both = Future.wait([client.courses(), client.upcoming()]);
      unawaited(Future<void>.delayed(const Duration(milliseconds: 50), calendar.complete));
      await both;

      expect(server.log.indexOf('answered /calendar/view.php?view=upcoming'),
          lessThan(server.log.indexOf('POST /login/index.php')));
      expect(server.loginCount, 1);
      expect(creds.refused, isEmpty);
    });

    test('a request made during a login waits for it', () async {
      late Future<List<Object>> later;
      server.beforeLoginAnswers = () async {
        later = client.upcoming(); // not awaited: it waits for this login
      };
      await client.courses();
      await later;

      expect(server.log.lastIndexOf('GET /calendar/view.php?view=upcoming'),
          greaterThan(server.log.indexOf('GET /login/index.php?testsession=1')));
      expect(server.loginCount, 1);
    });

    test('a session lost at testsession is not a refused password: it logs in again', () async {
      server.loseNextSessions = 1;
      expect(await client.courses(), isNotEmpty);
      expect(server.loginCount, 2);
      expect(creds.refused, isEmpty);
    });

    test('a session lost twice is LoginRequired, without the password marked refused', () async {
      server.loseNextSessions = 2;
      await expectLater(client.courses(), throwsA(isA<LoginRequired>()));
      expect(server.loginCount, 2);
      expect(creds.refused, isEmpty);

      // The rest of the refresh doesn't post it again...
      await expectLater(client.upcoming(), throwsA(isA<LoginRequired>()));
      expect(server.loginCount, 2);
      // ...but the student asking does.
      await client.ensureLoggedIn();
      expect(server.loginCount, 3);
      expect(await client.courses(), isNotEmpty);
    });
  });

  group('bad or missing credentials', () {
    test('a rejected password throws LoginRequired after one attempt', () async {
      creds.saved = const Credentials('student', 'wrong');
      await expectLater(
        client.courses(),
        throwsA(isA<LoginRequired>().having((e) => e.service, 'service', Service.eclass)),
      );
      expect(server.loginCount, 1);
      expect(server.log.where((l) => l == 'GET /'), hasLength(1)); // no retry
      expect(creds.refused[Service.eclass]?.password, 'wrong');
    });

    test('ensureLoggedIn() with a rejected password throws LoginRequired', () async {
      creds.saved = const Credentials('student', 'wrong');
      await expectLater(client.ensureLoggedIn(), throwsA(isA<LoginRequired>()));
    });

    test('no saved login throws LoginRequired without posting anything', () async {
      creds.saved = null;
      await expectLater(client.upcoming(), throwsA(isA<LoginRequired>()));
      expect(server.loginCount, 0);
    });
  });

  group('isRefusedLogin', () {
    Uri at(String q) => Uri.parse('https://eclass.inha.ac.kr/login.php$q');
    test('a wrong password (errorcode 3) is refused', () {
      expect(isRefusedLogin(at('?errorcode=3'), tookPassword: false), isTrue);
    });
    test('a session that did not hold (errorcode 1) is not', () {
      expect(isRefusedLogin(at('?errorcode=1'), tookPassword: false), isFalse);
    });
    test('a login that reached testsession is not, whatever came after', () {
      expect(isRefusedLogin(at('?errorcode=3'), tookPassword: true), isFalse);
    });
    test('with no reason given it counts as refused', () {
      expect(isRefusedLogin(at(''), tookPassword: false), isTrue);
    });
  });
}
