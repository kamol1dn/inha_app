import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/credentials.dart';
import '../../core/session.dart';
import '../../models/models.dart';
import 'eclass_api.dart';
import 'eclass_links.dart';
import 'eclass_parsers.dart';

/// [EclassApi] over eClass's HTML pages: posts the login form, keeps the
/// session cookie in the [Sessions] cookie jar, and parses what comes back.
///
/// Every fetch that lands on the login page (session expired) logs in once
/// with the saved credentials and retries once.
class EclassClient implements EclassApi {
  EclassClient(this._sessions, this._credentials);

  static final Uri base = eclassBase;
  static const _maxLoginRedirects = 5;

  final Sessions _sessions;
  final CredentialStore _credentials;

  /// Wraps a login that is about to run, so the app can say so.
  Future<void> Function(Future<void> Function() login)? loginStep;

  /// The login in progress, shared so parallel fetches that all find the
  /// session expired trigger one login, not several.
  Future<void>? _loggingIn;

  /// Requests on the wire. A login waits for them, and new requests wait for
  /// the login: eClass answers a request sent with an expired cookie with a
  /// fresh guest cookie, and one landing mid-login replaces the login's cookie
  /// in the jar, so the login's own testsession check fails.
  final _onWire = <Future<void>>{};

  /// When a login last failed although eClass took the password, so the other
  /// fetches of the same refresh don't each post it again.
  DateTime? _sessionLostAt;
  static const _sessionLostLasts = Duration(seconds: 30);

  /// The sesskey and user id the AJAX call needs, from the last page read.
  (String, int)? _ajaxKeys;

  Dio get _dio => _sessions.client(Service.eclass);

  @override
  Future<void> ensureLoggedIn() async {
    final res = await _get('/');
    // Asked for (Save and test, a WebView): tried even right after a lost session.
    if (_isLoggedOut(res)) await _login(retryLost: true);
  }

  @override
  Future<List<Course>> courses() => _fetchList('/', parseCourses);

  @override
  Future<List<Deadline>> upcoming() =>
      _fetchList('/calendar/view.php?view=upcoming', parseUpcoming);

  @override
  Future<List<Deadline>> upcomingIn(Course course) => _fetchList(
      '/calendar/view.php?view=upcoming&course=${course.id}', parseUpcoming,
      optional: true);

  @override
  Future<CourseAttendance> attendance(Course course) async {
    final classes = _fetchList<AttendanceEntry>(
        '/local/ubattendance/my_status.php?id=${course.id}', parseAttendance,
        optional: true);
    final vods = _fetchList<VodProgress>(
        '/report/ubcompletion/user_progress.php?id=${course.id}', parseVodProgress,
        optional: true);
    final modules = _vodModules(course);
    // Wait on them together so a failure in one never goes unhandled.
    await Future.wait([classes, vods, modules]);
    return CourseAttendance(course: course, classes: await classes, vods: withVodModules(await vods, await modules));
  }

  /// The course's VOD list, for the module ids. Only the links depend on it, so
  /// it never fails the course's attendance, unless the session did.
  Future<List<(String, int)>> _vodModules(Course course) async {
    try {
      return await _fetchList<(String, int)>('/mod/vod/index.php?id=${course.id}', parseVodModules, optional: true);
    } on DioException {
      return const [];
    } on ParseError {
      return const [];
    }
  }

  @override
  Future<({bool done, DateTime? at})?> submission(Deadline d) async {
    final id = d.moduleId;
    if (id == null) return null;
    final (path, parse) = switch (d.kind) {
      DeadlineKind.assignment => ('/mod/assign/view.php?id=$id', parseAssignSubmission),
      DeadlineKind.quiz => ('/mod/quiz/view.php?id=$id', parseQuizSubmission),
      _ => (null, null),
    };
    if (path == null || parse == null) return null;
    return (await _fetchList(path, (html) => [parse(html)])).single;
  }

  @override
  Future<CourseGrades> courseGrades(Course course) async {
    final book = await _fetchList<CourseGrades>(
      '/grade/report/user/index.php?id=${course.id}',
      (html) => [?parseGradeBook(html, course)],
      optional: true,
    );
    if (book.isNotEmpty) return book.single;

    // A closed grades page answers 404 "Can not view grades".
    final assignments = _fetchList<GradeItem>(
        '/mod/assign/index.php?id=${course.id}', (html) => parseActivityGrades(html, 'assign'),
        optional: true);
    final quizzes = _fetchList<GradeItem>(
        '/mod/quiz/index.php?id=${course.id}', (html) => parseActivityGrades(html, 'quiz'),
        optional: true);
    await Future.wait([assignments, quizzes]);
    final items = [...await Future.wait((await assignments).map(_withAssignMax)), ...await quizzes];
    return CourseGrades(
        course: course, source: items.isEmpty ? GradeSource.none : GradeSource.activities, items: items);
  }

  @override
  Future<List<EclassNotification>> notifications() async {
    for (var attempt = 0;; attempt++) {
      final (sesskey, userId) = _ajaxKeys ?? await _readAjaxKeys();
      try {
        final res = await _send(() => _dio.post<String>(
              base.resolve('/lib/ajax/service.php?sesskey=${Uri.encodeQueryComponent(sesskey)}').toString(),
              data: jsonEncode([
                {
                  'index': 0,
                  'methodname': 'message_popup_get_popup_notifications',
                  'args': {'useridto': userId, 'newestfirst': true, 'limit': 20, 'offset': 0},
                }
              ]),
              options: Options(contentType: Headers.jsonContentType, responseType: ResponseType.plain),
            ));
        final status = res.statusCode ?? 0;
        if (status >= 400) {
          throw DioException.badResponse(statusCode: status, requestOptions: res.requestOptions, response: res);
        }
        return parseNotifications(res.data ?? '');
      } on Exception {
        // Most likely an expired sesskey: read the keys again, once.
        _ajaxKeys = null;
        if (attempt >= 1) rethrow;
      }
    }
  }

  Future<(String, int)> _readAjaxKeys() async {
    final keys = await _fetchList<(String, int)>('/', (html) {
      final (sesskey, userId) = (extractSesskey(html), parseUserId(html));
      if (sesskey == null || userId == null) throw ParseError('eClass session key');
      return [(sesskey, userId)];
    });
    return _ajaxKeys = keys.single;
  }

  /// The assignment list gives a mark without its maximum; the assignment's
  /// own page has both. A page that fails only costs the "/ 100".
  Future<GradeItem> _withAssignMax(GradeItem item) async {
    final id = item.moduleId;
    if (!item.marked || item.max != null || id == null) return item;
    try {
      final max = await _fetchList<double>(
          '/mod/assign/view.php?id=$id', (html) => [?parseAssignMax(html)]);
      return max.isEmpty ? item : item.withMax(max.single);
    } on DioException {
      return item;
    } on ParseError {
      return item;
    }
  }

  /// GETs [path] and parses it, logging in and retrying once if the session
  /// had expired. With [optional], a 404 or a redirect to some other page
  /// (the course does not have this page) gives an empty list.
  Future<List<E>> _fetchList<E>(
    String path,
    List<E> Function(String html) parse, {
    bool optional = false,
  }) async {
    var res = await _get(path);
    if (_isLoggedOut(res)) {
      await _login();
      res = await _get(path);
      if (_isLoggedOut(res)) {
        throw LoginRequired(Service.eclass, 'eClass logged in but did not keep the session');
      }
    }

    final status = res.statusCode ?? 0;
    if (optional && (status == 404 || _redirectedAway(res, path))) return <E>[];
    if (status >= 400) {
      throw DioException.badResponse(
          statusCode: status, requestOptions: res.requestOptions, response: res);
    }
    return parse(res.data ?? '');
  }

  Future<Response<String>> _get(String path) => _send(() => _dio.get<String>(
        base.resolve(path).toString(),
        options: Options(responseType: ResponseType.plain),
      ));

  /// Sends a request once no login is running, and counts it as on the wire.
  Future<Response<String>> _send(Future<Response<String>> Function() request) async {
    for (Future<void>? login; (login = _loggingIn) != null;) {
      await login!.then((_) {}, onError: (_) {});
    }
    final res = request();
    final done = res.then((_) {}, onError: (_) {});
    _onWire.add(done);
    done.whenComplete(() => _onWire.remove(done));
    return res;
  }

  Future<void> _login({bool retryLost = false}) {
    final lost = _sessionLostAt;
    if (!retryLost && _loggingIn == null && lost != null && DateTime.now().difference(lost) < _sessionLostLasts) {
      return Future.error(LoginRequired(Service.eclass, 'eClass took the login but did not keep the session'));
    }
    return _loggingIn ??= (loginStep?.call(_postLogin) ?? _postLogin()).whenComplete(() => _loggingIn = null);
  }

  Future<void> _postLogin() async {
    final creds = await _credentials.read(Service.eclass);
    if (creds == null || creds.username.isEmpty || creds.password.isEmpty) {
      throw LoginRequired(Service.eclass, 'No eClass login saved');
    }
    if (await _credentials.isRefused(Service.eclass, creds)) {
      throw LoginRequired(Service.eclass, 'eClass rejected the saved login');
    }
    _ajaxKeys = null; // they belong to the session that ended

    // Let the requests already sent land first, so none of their guest
    // cookies can replace the one the login gets.
    while (_onWire.isNotEmpty) {
      await Future.wait(_onWire.toList());
    }

    if (await _postLoginForm(creds)) {
      _sessionLostAt = null;
      return;
    }
    // eClass took the password and lost the session on the way (its
    // testsession check failed): once more, from fresh cookies.
    await _sessions.reset(Service.eclass);
    if (await _postLoginForm(creds)) {
      _sessionLostAt = null;
      return;
    }
    _sessionLostAt = DateTime.now();
    throw LoginRequired(Service.eclass, 'eClass took the login but did not keep the session');
  }

  /// Posts the login form and follows its redirects. True when it logged in;
  /// false when eClass took the password but the session did not hold. A
  /// refused password is remembered and thrown as [LoginRequired].
  Future<bool> _postLoginForm(Credentials creds) async {
    var at = base.resolve('/login/index.php');
    var tookPassword = false;
    var res = await _dio.post<String>(
      at.toString(),
      data: {'username': creds.username, 'password': creds.password},
      options: _manualRedirects(contentType: Headers.formUrlEncodedContentType),
    );

    // Follow redirects by hand: with followRedirects on, the cookie manager
    // only sees the final response, and the fresh MoodleSession cookie that
    // the login redirect sets would be lost. Moodle answers a good login with
    // 303 → /login/index.php?testsession=<id> → 303 → the dashboard.
    for (var hop = 0; hop < _maxLoginRedirects && _isRedirect(res); hop++) {
      final location = res.headers.value('location');
      if (location == null) break;
      at = at.resolve(location);
      // Moodle sends a login here only once the password is right.
      if (at.queryParameters.containsKey('testsession')) tookPassword = true;
      res = await _dio.get<String>(at.toString(), options: _manualRedirects());
    }

    // A failed login ends on the login form again, at eClass's own
    // /login.php?errorcode=<n>: 3 is a wrong password, 1 a session that did
    // not hold (Moodle's "cookies are not enabled").
    if (isLoginPage(res.data ?? '')) {
      if (!isRefusedLogin(at, tookPassword: tookPassword)) return false;
      await _credentials.markRefused(Service.eclass, creds);
      throw LoginRequired(Service.eclass, 'eClass rejected the saved login');
    }
    final status = res.statusCode ?? 0;
    if (status >= 400) {
      throw DioException.badResponse(
          statusCode: status, requestOptions: res.requestOptions, response: res);
    }
    return true;
  }

  Options _manualRedirects({String? contentType}) => Options(
        followRedirects: false,
        responseType: ResponseType.plain,
        contentType: contentType,
        validateStatus: (code) => code != null && code < 500,
      );

  static bool _isRedirect(Response<Object?> res) {
    final code = res.statusCode ?? 0;
    return code >= 300 && code < 400;
  }

  /// Where the response actually came from, after any redirects.
  static Uri _finalUri(Response<Object?> res) =>
      res.requestOptions.uri.resolveUri(res.realUri);

  /// True when eClass answered with (or redirected to) its login page.
  static bool _isLoggedOut(Response<String> res) {
    final at = _finalUri(res);
    if (at.path.startsWith('/login/')) return true;
    if (_isRedirect(res)) {
      final location = res.headers.value('location');
      if (location != null && at.resolve(location).path.startsWith('/login/')) return true;
    }
    final body = res.data ?? '';
    if (body.contains('password') && isLoginPage(body)) return true;
    // Some pages (the calendar) render for guests too, empty. Every
    // logged-in page carries the logout link in its header.
    final status = res.statusCode ?? 0;
    return status >= 200 && status < 300 && !body.contains('/login/logout.php');
  }

  /// True when eClass sent us somewhere other than [path] (but not to login).
  static bool _redirectedAway(Response<Object?> res, String path) =>
      res.redirects.isNotEmpty && _finalUri(res).path != base.resolve(path).path;
}

/// Whether a login that ended on the login form at [at] was a refused
/// password. eClass says why in `errorcode`: 3 is a wrong password, 2 a
/// username it won't take; any other code (1, a session that did not hold) is
/// not about the login. One that passed Moodle's testsession step
/// ([tookPassword]) had the right password, whatever came after. With nothing
/// to go by it counts as refused, so a wrong password is never posted twice.
bool isRefusedLogin(Uri at, {required bool tookPassword}) {
  if (tookPassword) return false;
  final code = at.queryParameters['errorcode'];
  return code == null || code == '2' || code == '3';
}
