import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../ai/chat.dart';
import '../data/absence.dart';
import '../data/app_data.dart';
import '../data/rail.dart';
import '../models/models.dart';
import '../ui/theme/app_text.dart';
import '../ui/theme/status_colors.dart';
import 'absence_widgets.dart';
import 'common.dart';
import 'details.dart';
import 'rail_rows.dart';

/// The cards show_widget draws in an answer (docs/AI.md, Widgets): rows on
/// paper with rules, like the rest of the app, never a Card.
class AiWidgetView extends StatelessWidget {
  final AiWidgetPart part;
  final AiChat chat;
  const AiWidgetView(this.part, this.chat, {super.key});

  @override
  Widget build(BuildContext context) {
    final title = part.input['title'];
    final body = switch (part.kind) {
      'deadlines' => _deadlines(context),
      'attendance' => _attendance(context),
      'schedule' => _schedule(context),
      'bar_chart' => _BarChart(part.input),
      'table' => _Table(part.input),
      'checklist' => _Checklist(part.input),
      _ => const SizedBox.shrink(),
    };
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Rule(),
        if (title is String && title.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(gutter, 12, gutter, 4),
            child: Text(title, style: t.textTheme.titleMedium),
          ),
        body,
        const Rule(),
      ]),
    );
  }

  Widget _deadlines(BuildContext context) {
    final data = context.watch<AppData>();
    final att = data.attendance.data?.value ?? const <CourseAttendance>[];
    final now = DateTime.now();
    final list = chat.deadlinesOf(part.input['ids'] as List);
    return Column(children: [
      for (final (i, d) in list.indexed)
        DueRow(d, attendance: att, now: now, showDay: true, lineAbove: i > 0, lineBelow: i < list.length - 1),
    ]);
  }

  Widget _attendance(BuildContext context) {
    final data = context.watch<AppData>();
    final t = Theme.of(context);
    final limits = data.prefs.absenceLimits;
    final courses = chat.coursesOf(part.input['courses'] as List);
    return Column(children: [
      for (final (i, c) in courses.indexed) ...[
        if (i > 0) const Rule(),
        InkWell(
          onTap: () => openCourse(context, c.course),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: gutter, vertical: 12),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(c.course.name, style: t.textTheme.bodyLarge),
                  const SizedBox(height: 2),
                  _absenceLine(context, AbsenceState.of(c, limits)),
                ]),
              ),
              const SizedBox(width: 12),
              TallyCount(AbsenceState.of(c, limits)),
            ]),
          ),
        ),
      ],
    ]);
  }

  Widget _absenceLine(BuildContext context, AbsenceState a) {
    final t = Theme.of(context);
    final s = a.status;
    final line = [a.line, ?a.tag].join(' · ');
    if (s == null) return Text(line, style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant));
    return StatusLine(s, line, padding: EdgeInsets.zero);
  }

  Widget _schedule(BuildContext context) {
    final data = context.watch<AppData>();
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch('${part.input['date']}')!;
    final day = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    final t = Theme.of(context);
    final off = data.classFree.contains(day);
    final lessons = lessonsOn(data.lessons.data?.value ?? const [], day, off: data.classFree);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      RailHeader(dayHeaderFor(day), lineAbove: false, lineBelow: lessons.isNotEmpty),
      if (lessons.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(gutter, 4, gutter, 12),
          child: Text(off ? 'Exam period: no classes.' : 'No classes.',
              style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        ),
      for (final (i, l) in lessons.indexed)
        ClassRow(l, showTeacher: true, lineAbove: true, lineBelow: i < lessons.length - 1),
    ]);
  }
}

String dayHeaderFor(DateTime day) {
  const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${days[day.weekday - 1]} ${day.day} ${months[day.month - 1]}';
}

String _num(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');

class _BarChart extends StatelessWidget {
  final Map<String, dynamic> input;
  const _BarChart(this.input);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final bars = [for (final b in input['bars'] as List) b as Map];
    final unit = input['unit'] is String && (input['unit'] as String).isNotEmpty ? ' ${input['unit']}' : '';
    final largest = bars.map((b) => (b['max'] as num?) ?? (b['value'] as num)).fold<num>(0, (a, b) => b > a ? b : a);
    return Padding(
      padding: const EdgeInsets.fromLTRB(gutter, 8, gutter, 12),
      child: Column(children: [
        for (final b in bars)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: Text('${b['label']}', style: t.textTheme.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 12),
                Text(
                  b['max'] is num ? '${_num(b['value'] as num)} of ${_num(b['max'] as num)}$unit' : '${_num(b['value'] as num)}$unit',
                  style: t.textTheme.numeralSmall,
                ),
              ]),
              const SizedBox(height: 4),
              LayoutBuilder(builder: (context, box) {
                final full = (b['max'] as num?) ?? largest;
                final share = full <= 0 ? 0.0 : ((b['value'] as num) / full).clamp(0, 1).toDouble();
                return Stack(children: [
                  Container(height: 8, decoration: BoxDecoration(color: t.colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(2))),
                  Container(
                      height: 8,
                      width: box.maxWidth * share,
                      decoration: BoxDecoration(color: t.colorScheme.primary, borderRadius: BorderRadius.circular(2))),
                ]);
              }),
            ]),
          ),
      ]),
    );
  }
}

class _Table extends StatelessWidget {
  final Map<String, dynamic> input;
  const _Table(this.input);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final columns = [for (final c in input['columns'] as List) '$c'];
    final rows = [
      for (final r in (input['rows'] as List? ?? const []))
        [for (var i = 0; i < columns.length; i++) i < (r as List).length ? '${r[i]}' : ''],
    ];
    Widget cell(String s, {bool head = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Text(s,
              style: head
                  ? t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)
                  : t.textTheme.bodyMedium),
        );
    final rule = BorderSide(color: t.colorScheme.outlineVariant);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: gutter - 8, vertical: 4),
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        border: TableBorder(horizontalInside: rule),
        children: [
          TableRow(children: [for (final c in columns) cell(c, head: true)]),
          for (final r in rows) TableRow(children: [for (final c in r) cell(c)]),
        ],
      ),
    );
  }
}

class _Checklist extends StatelessWidget {
  final Map<String, dynamic> input;
  const _Checklist(this.input);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(gutter, 4, gutter, 8),
      child: Column(children: [
        for (final item in input['items'] as List)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon((item as Map)['done'] == true ? Icons.check_box_outlined : Icons.check_box_outline_blank,
                  size: 20, color: item['done'] == true ? statusColors(context).of(Status.ok).fg : t.colorScheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(child: Text('${item['text']}', style: t.textTheme.bodyMedium)),
            ]),
          ),
      ]),
    );
  }
}

/// The small Markdown models write: paragraphs, bullet and numbered lists,
/// **bold**, *italic* and `code`. Anything else shows as written.
class AiMarkdown extends StatelessWidget {
  final String text;
  const AiMarkdown(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final base = t.textTheme.bodyLarge!;
    final blocks = <Widget>[];
    for (final para in text.trim().split(RegExp(r'\n\s*\n'))) {
      final lines = para.split('\n');
      for (final raw in lines) {
        final line = raw.trimRight();
        if (line.trim().isEmpty) continue;
        final bullet = RegExp(r'^(\s*)([-*•]|\d+[.)])\s+(.*)$').firstMatch(line);
        final heading = RegExp(r'^#{1,6}\s+(.*)$').firstMatch(line.trim());
        if (bullet != null) {
          final mark = bullet[2]!;
          final indent = bullet[1]!.length >= 2 ? 16.0 : 0.0;
          blocks.add(Padding(
            padding: EdgeInsets.only(left: indent, top: 2, bottom: 2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 20, child: Text(RegExp(r'^\d').hasMatch(mark) ? mark : '•', style: base)),
              Expanded(child: Text.rich(_inline(bullet[3]!, base, t), style: base)),
            ]),
          ));
        } else if (heading != null) {
          blocks.add(Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 2),
            child: Text.rich(_inline(heading[1]!, t.textTheme.titleMedium!, t)),
          ));
        } else {
          blocks.add(Text.rich(_inline(line.trim(), base, t), style: base));
        }
      }
      blocks.add(const SizedBox(height: 8));
    }
    if (blocks.isNotEmpty) blocks.removeLast();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: blocks);
  }

  static final _span = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`|(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])');

  TextSpan _inline(String s, TextStyle base, ThemeData t) {
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _span.allMatches(s)) {
      if (m.start > at) spans.add(TextSpan(text: s.substring(at, m.start)));
      if (m[1] != null) {
        spans.add(TextSpan(text: m[1], style: const TextStyle(fontWeight: FontWeight.w600)));
      } else if (m[2] != null) {
        spans.add(TextSpan(
            text: m[2],
            style: TextStyle(fontFamily: 'monospace', backgroundColor: t.colorScheme.surfaceContainerHighest)));
      } else {
        spans.add(TextSpan(text: m[3], style: const TextStyle(fontStyle: FontStyle.italic)));
      }
      at = m.end;
    }
    if (at < s.length) spans.add(TextSpan(text: s.substring(at)));
    return TextSpan(children: spans, style: base);
  }
}
