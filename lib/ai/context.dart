import '../data/absence.dart';
import '../data/app_data.dart';
import '../data/rail.dart';
import '../data/urgency.dart';
import '../models/models.dart';
import '../ui/format/format.dart';
import 'config.dart';

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _longDate(DateTime t) => '${_days[t.weekday - 1]} ${t.day} ${_months[t.month - 1]} ${t.year}';

/// The `<app_context>` block that opens each question (docs/AI.md, The
/// request): the time, and a few lines for each allowed scope. Nothing about
/// a scope that is off.
String appContext(AppData data, Set<AiScope> scopes, DateTime now) {
  final lines = <String>[
    'Now: ${_longDate(now)}, ${clock(now)} (Asia/Tashkent)',
    'Allowed: ${scopes.isEmpty ? 'nothing beyond this summary' : [for (final s in AiScope.values) if (scopes.contains(s)) s.name].join(', ')}',
  ];
  if (scopes.contains(AiScope.study)) {
    final lessons = data.lessons.data?.value;
    if (lessons == null) {
      lines.add('Next class: not loaded yet');
    } else {
      final next = _nextClass(lessons, now, data.classFree);
      lines.add(next == null
          ? 'Next class: none in the next 7 days'
          : 'Next class: ${next.$1.subject}${next.$1.kind.isEmpty ? '' : ', ${next.$1.kind.toLowerCase()}'}'
              '${next.$1.room.isEmpty ? '' : ', ${next.$1.room}'}, ${next.$1.start}–${next.$1.end} (${dayHeader(next.$2, now: now).toLowerCase()})');
    }
    final deadlines = data.deadlines.data?.value;
    if (deadlines == null) {
      lines.add('Due in the next 3 days: not loaded yet');
    } else {
      final att = data.attendance.data?.value ?? const <CourseAttendance>[];
      final open = deadlines.where((d) => isDue(d) && !isDone(d, att));
      final overdue = open.where((d) => d.end.isBefore(now) && now.difference(d.end) < const Duration(days: 2)).length;
      final soon = open.where((d) => !d.end.isBefore(now) && d.end.difference(now) <= const Duration(days: 3)).length;
      lines.add('Due in the next 3 days: $soon open, $overdue overdue');
    }
    final att = data.attendance.data?.value;
    if (att != null) {
      final limits = data.prefs.absenceLimits;
      final at = [
        for (final c in att)
          if (AbsenceState.of(c, limits) case final a when a.left != null && a.left! <= 0) '${c.course.name} (${a.used} of ${a.limit})',
      ];
      if (at.isNotEmpty) lines.add('Absence limit reached: ${at.join(', ')}');
    }
    if (data.exams(now) case final m?) lines.add('Exam period: ${m.period.name} exams, ${dayRange(m.period.first, m.period.last, now: now)}');
  }
  if (scopes.contains(AiScope.grades)) {
    final g = data.grades.data?.value;
    lines.add(g == null ? 'GPA: not loaded yet' : 'GPA: ${g.gpa.toStringAsFixed(2)} of 4.5');
  }
  if (scopes.contains(AiScope.mail)) {
    final n = data.mailUnread.data?.value;
    lines.add(n == null ? 'Unread mail: not loaded yet' : 'Unread mail: $n');
  }
  return '<app_context>\n${lines.join('\n')}\n</app_context>';
}

(Lesson, DateTime)? _nextClass(List<Lesson> lessons, DateTime now, Set<DateTime> off) {
  for (var i = 0; i < 8; i++) {
    final day = DateTime(now.year, now.month, now.day + i);
    for (final l in lessonsOn(lessons, day, off: off)) {
      if (lessonEnd(l, day).isAfter(now)) return (l, day);
    }
  }
  return null;
}
