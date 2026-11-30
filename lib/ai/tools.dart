import 'dart:convert';

import '../core/cache.dart';
import '../data/absence.dart';
import '../data/app_data.dart';
import '../data/exams.dart' show sittingsLine;
import '../data/rail.dart';
import '../data/scores.dart' show CourseScore;
import '../data/urgency.dart';
import '../models/models.dart';
import '../services/edupage/timetable_api.dart' show CampusLesson;
import '../notifications/rules.dart' show reminderStem;
import '../ui/format/format.dart';

/// A tool call that can't be answered: goes back with is_error, never ends the loop.
class AiToolError implements Exception {
  final String message;
  const AiToolError(this.message);
  @override
  String toString() => message;
}

String _two(int n) => n.toString().padLeft(2, '0');

/// Local ISO 8601 without offset: 2026-12-03T11:00 (docs/AI.md, Tools).
String isoMinute(DateTime t) => '${isoDate(t)}T${_two(t.hour)}:${_two(t.minute)}';
String isoDate(DateTime t) => '${t.year}-${_two(t.month)}-${_two(t.day)}';
String? _asOf<T>(Snapshot<T> s) => s.data == null ? null : isoMinute(s.data!.fetchedAt);

DateTime _date(Object? v, String field) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch('${v ?? ''}'.trim());
  if (m == null) throw AiToolError('$field must be a date like 2026-12-03.');
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

bool _has(String text, String? part) => part == null || part.trim().isEmpty || text.toLowerCase().contains(part.trim().toLowerCase());

/// The read tools, answered from what the app already has (docs/AI.md, Tools).
/// Each returns the JSON text of its result or throws [AiToolError].
class AiReadTools {
  final AppData data;
  final DateTime Function() clock;
  AiReadTools(this.data, {this.clock = DateTime.now});

  static const names = {
    'get_schedule',
    'get_deadlines',
    'get_attendance',
    'get_exams',
    'search_timetable',
    'get_grades',
    'get_course_scores',
    'search_mail',
    'read_mail',
  };

  /// What the step line says while [tool] runs.
  static String step(String tool) => switch (tool) {
        'get_schedule' => 'Reading the timetable…',
        'get_deadlines' => 'Reading deadlines…',
        'get_attendance' => 'Reading attendance…',
        'get_exams' => 'Reading the exam timetable…',
        'search_timetable' => 'Searching the university timetable…',
        'get_grades' => 'Reading grades…',
        'get_course_scores' => 'Reading scores…',
        'search_mail' => 'Searching mail…',
        'read_mail' => 'Reading a message…',
        _ => 'Working…',
      };

  Future<String> run(String tool, Map<String, dynamic> input) async => jsonEncode(switch (tool) {
        'get_schedule' => schedule(input),
        'get_deadlines' => deadlines(input),
        'get_attendance' => attendance(input),
        'get_exams' => exams(),
        'search_timetable' => await searchTimetable(input),
        'get_grades' => grades(),
        'get_course_scores' => courseScores(input),
        'search_mail' => await searchMail(input),
        'read_mail' => await readMail(input),
        _ => throw AiToolError('Unknown tool $tool.'),
      });

  Map<String, dynamic> schedule(Map<String, dynamic> input) {
    final from = _date(input['from'], 'from'), to = _date(input['to'], 'to');
    if (to.isBefore(from)) throw const AiToolError('to is before from.');
    if (to.difference(from).inDays > 13) throw const AiToolError('At most 14 days at once.');
    final s = data.lessons;
    if (s.data == null) throw AiToolError(s.error == null ? 'The timetable is not loaded yet.' : 'The timetable could not be loaded: ${s.error}');
    final off = data.classFree;
    return {
      'as_of': _asOf(s),
      'classes': [
        for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1))
          if (off.contains(d))
            {'date': isoDate(d), 'note': 'exam period, no classes'}
          else
            for (final l in lessonsOn(s.data!.value, d))
              {
                'date': isoDate(d),
                'course': l.subject,
                'kind': l.kind,
                'room': l.room,
                'teacher': l.teacher,
                'start': isoMinute(lessonStart(l, d)),
                'end': isoMinute(lessonEnd(l, d)),
              },
      ],
    };
  }

  String _status(Deadline d, List<CourseAttendance> att, DateTime now) {
    if (d.dismissed) return 'marked done';
    if (d.done) return 'submitted';
    if (vodWatched(d, att) == true) return 'watched';
    return d.end.isBefore(now) ? 'overdue' : 'open';
  }

  /// A deadline as the tools and widgets name it: its dismissal key.
  static String deadlineId(Deadline d) => reminderStem(d);

  Map<String, dynamic> deadlines(Map<String, dynamic> input) {
    final s = data.deadlines;
    if (s.data == null) throw AiToolError(s.error == null ? 'eClass deadlines are not loaded yet.' : 'eClass could not be loaded: ${s.error}');
    final att = data.attendance.data?.value ?? const <CourseAttendance>[];
    final now = clock();
    final all = input['include_done'] == true;
    final course = input['course'] as String?;
    return {
      'as_of': _asOf(s),
      'deadlines': [
        for (final d in s.data!.value)
          if (isDue(d) && _has(d.courseName, course))
            // Finished more than 2 days ago is left out: submitted then, or due then
            // (overdue, watched, marked done). docs/AI.md, Tools.
            if (_status(d, att, now) case final status
                when all ||
                    status == 'open' ||
                    now.difference(status == 'submitted' ? (d.doneAt ?? d.end) : d.end) < const Duration(days: 2))
              {
                'id': deadlineId(d),
                'title': rowTitle(d.title),
                'course': d.courseName,
                'kind': d.kind.name,
                'opens': d.start == null ? null : isoMinute(d.start!),
                'due': isoMinute(d.end),
                'status': status,
              },
      ],
    };
  }

  static String absenceStatus(CourseAttendance c, AbsenceState a) {
    if (c.classes.isEmpty) return 'no attendance record';
    final left = a.left;
    if (left == null) return 'limit not set';
    if (left < 0) return 'over limit';
    if (left == 0) return 'at limit';
    return a.trouble ? 'warning' : 'ok';
  }

  Map<String, dynamic> attendance(Map<String, dynamic> input) {
    final s = data.attendance;
    if (s.data == null) throw AiToolError(s.error == null ? 'Attendance is not loaded yet.' : 'Attendance could not be loaded: ${s.error}');
    final limits = data.prefs.absenceLimits;
    return {
      'as_of': _asOf(s),
      'courses': [
        for (final c in s.data!.value)
          if (_has(c.course.name, input['course'] as String?))
            if (AbsenceState.of(c, limits) case final a)
              {
                'course': c.course.name,
                'absences': a.used,
                'lates': c.count(AttendanceMark.late),
                'limit': a.limit,
                'left': a.left,
                'status': absenceStatus(c, a),
                'vods_watched': c.vods.where((v) => v.done).length,
                'vods_total': c.vods.length,
              },
      ],
    };
  }

  Map<String, dynamic> exams() {
    final m = data.exams(clock());
    if (m == null) return {'no_exams': true};
    return {
      'period': '${m.period.name}, ${m.period.term}',
      'exams': [
        for (final e in m.exams)
          {
            'course': e.course.name,
            'date': isoDate(e.exam.start),
            'start': isoMinute(e.exam.start),
            'end': isoMinute(e.exam.end),
            'room': e.room ?? (e.exam.rooms.isEmpty ? null : 'one of ${e.exam.rooms.join(', ')}'),
            if (e.sittings > 1) 'note': sittingsLine(e),
          },
      ],
      if (m.unlisted.isNotEmpty) 'not_in_exam_timetable': [for (final c in m.unlisted) c.name],
    };
  }

  static String _loose(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), '');

  static const timetableLimit = 60;

  Future<Map<String, dynamic>> searchTimetable(Map<String, dynamic> input) async {
    final day = _date(input['date'], 'date');
    String? filter(String key) => switch (input[key]) { final String v when v.trim().isNotEmpty => _loose(v), _ => null };
    final room = filter('room'), teacher = filter('teacher'), group = filter('group'), course = filter('course');
    int? at;
    if (input['at'] case final String v when v.trim().isNotEmpty) {
      final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(v.trim());
      if (m == null) throw const AiToolError('at must be a time like 14:30.');
      at = int.parse(m[1]!) * 60 + int.parse(m[2]!);
    }
    if (room == null && teacher == null && group == null && course == null && at == null) {
      throw const AiToolError('Give at least one of room, teacher, group, course or at.');
    }
    final Cached<List<CampusLesson>> campus;
    try {
      campus = await data.campusTimetable();
    } catch (e) {
      throw AiToolError('The EduPage timetable could not be loaded: $e');
    }
    int minutes(String hhmm) => int.parse(hhmm.split(':')[0]) * 60 + int.parse(hhmm.split(':')[1]);
    final found = [
      for (final c in campus.value)
        if (c.lesson.weekday == day.weekday &&
            (room == null || _loose(c.lesson.room).contains(room)) &&
            (teacher == null || _loose(c.lesson.teacher).contains(teacher)) &&
            (course == null || _loose(c.lesson.subject).contains(course)) &&
            (group == null || c.groups.any((g) => _loose(g).contains(group))) &&
            (at == null || (minutes(c.lesson.start) <= at && at < minutes(c.lesson.end))))
          c,
    ]..sort((a, b) => minutes(a.lesson.start).compareTo(minutes(b.lesson.start)));
    return {
      'as_of': isoMinute(campus.fetchedAt),
      'date': isoDate(day),
      if (data.classFree.contains(day)) 'note': 'This day is in an exam period: the regular timetable may not apply.',
      'classes': [
        for (final c in found.take(timetableLimit))
          {
            'course': c.lesson.subject,
            'groups': c.groups,
            'room': c.lesson.room,
            'teacher': c.lesson.teacher,
            'start': isoMinute(lessonStart(c.lesson, day)),
            'end': isoMinute(lessonEnd(c.lesson, day)),
          },
      ],
      if (found.length > timetableLimit) 'truncated': '${found.length - timetableLimit} more; narrow the filters.',
    };
  }

  Map<String, dynamic> grades() {
    final s = data.grades;
    if (s.data == null) throw AiToolError(s.error == null ? 'INS grades are not loaded yet.' : 'INS could not be loaded: ${s.error}');
    final r = s.data!.value;
    final terms = <int, List<GradeRecord>>{};
    for (final g in r.records) {
      terms.putIfAbsent(g.termKey, () => []).add(g);
    }
    final keys = terms.keys.toList()..sort((a, b) => b.compareTo(a));
    return {
      'as_of': _asOf(s),
      'gpa': r.gpa,
      'gpa_scale': 4.5,
      'credits': r.creditsEarned,
      'terms': [
        for (final k in keys)
          {
            'term': terms[k]!.first.term,
            'term_gpa': termGpa(terms[k]!),
            'courses': [
              for (final g in terms[k]!) {'course': g.name, 'credits': g.credits, 'grade': g.graded ? g.letter : 'not graded yet'},
            ],
          },
      ],
    };
  }

  Map<String, dynamic> courseScores(Map<String, dynamic> input) {
    final s = data.courseGrades;
    if (s.data == null) throw AiToolError(s.error == null ? 'eClass scores are not loaded yet.' : 'eClass scores could not be loaded: ${s.error}');
    final want = '${input['course'] ?? ''}'.trim();
    if (want.isEmpty) throw const AiToolError('course is required.');
    final list = s.data!.value;
    final found = list.where((g) => g.course.name.toLowerCase() == want.toLowerCase()).firstOrNull ??
        list.where((g) => _has(g.course.name, want)).firstOrNull;
    if (found == null) {
      throw AiToolError('No course matches "$want". Courses: ${list.map((g) => g.course.name).join(', ')}.');
    }
    final names = {
      ...found.categories.map((c) => c.name),
      for (final i in found.items)
        if (!found.categories.any((c) => c.name == i.category)) i.category,
    };
    final score = CourseScore.of(found);
    double round(double v) => (v * 100).roundToDouble() / 100;
    return {
      'as_of': _asOf(s),
      'course': found.course.name,
      'total': score != null ? round(score.accumulated) : found.percent,
      'out_of': score?.outOf ?? 100,
      if (found.source == GradeSource.activities) 'note': 'The grades page is closed; these come from the assignment and quiz lists, without weights.',
      if (found.source == GradeSource.none) 'note': 'eClass shows no marks for this course.',
      'categories': [
        for (final n in names)
          {
            'name': n.isEmpty ? 'Course' : n,
            'weight': found.categories.where((c) => c.name == n).firstOrNull?.weight,
            'items': [
              for (final i in found.items)
                if (i.category == n)
                  {
                    'title': i.name,
                    'score': i.marked ? (i.grade ?? i.mark) : null,
                    'max': i.max,
                    'weight': i.weight,
                  },
            ],
          },
      ],
    };
  }

  static const _folders = {
    'inbox': MailFolder.inbox,
    'sent': MailFolder.sent,
    'drafts': MailFolder.drafts,
    'deleted': MailFolder.deleted,
    'junk': MailFolder.junk,
  };

  Future<Map<String, dynamic>> searchMail(Map<String, dynamic> input) async {
    final folder = _folders[input['folder'] ?? 'inbox'] ?? (throw AiToolError('Unknown folder ${input['folder']}.'));
    final limit = ((input['limit'] as num?)?.toInt() ?? 10).clamp(1, 25);
    final query = '${input['query'] ?? ''}'.trim();
    final List<MailHeader> found;
    try {
      found = query.isEmpty ? await data.mail.folder(folder, limit: limit) : await data.mail.search(folder, query, limit: limit);
    } catch (e) {
      throw AiToolError('Mail could not be searched: $e');
    }
    return {
      'messages': [
        for (final m in found.take(limit))
          {
            'id': m.id,
            'from': m.from,
            'to': m.to,
            'subject': m.subject,
            'received': isoMinute(m.received),
            'unread': m.unread,
            'attachments': m.hasAttachments,
            'preview': m.preview.length > 200 ? '${m.preview.substring(0, 200)}…' : m.preview,
          },
      ],
    };
  }

  static const bodyLimit = 20000;

  Future<Map<String, dynamic>> readMail(Map<String, dynamic> input) async {
    final id = '${input['id'] ?? ''}'.trim();
    if (id.isEmpty) throw const AiToolError('id is required.');
    final MailMessage m;
    try {
      m = await data.mail.message(id);
    } catch (e) {
      throw AiToolError('That message could not be read: $e');
    }
    String line(List<MailAddress> l) => l.map((a) => a.label).join(', ');
    final cut = m.body.length > bodyLimit;
    return {
      'id': m.id,
      'from': m.fromAddress.isEmpty ? m.from : '${m.from} <${m.fromAddress}>',
      'to': line(m.to),
      'cc': line(m.cc),
      'subject': m.subject,
      'received': isoMinute(m.received),
      'attachments': [for (final a in m.attachments) a.name],
      'body': cut ? m.body.substring(0, bodyLimit) : m.body,
      'truncated': cut,
    };
  }
}
