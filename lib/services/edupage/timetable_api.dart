import '../../models/models.dart';
import 'timetable_parser.dart' show CampusLesson;

export 'timetable_parser.dart' show CampusLesson;

/// The public EduPage timetable at iut.edupage.org. No login.
abstract class TimetableApi {
  /// All weekly lessons for [classGroup] (e.g. "ICE23-1"), minus subjects
  /// whose name contains any of [excludeSubjects] (dropped courses).
  Future<List<Lesson>> lessons(String classGroup, {Set<String> excludeSubjects = const {}});

  /// Class groups EduPage knows, for the picker in Settings.
  Future<List<String>> classGroups();

  /// Every class in the week, for every group, room and teacher (Ask AI's search_timetable).
  Future<List<CampusLesson>> campus();
}
