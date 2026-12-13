final collegeOrigin = Uri.https('college.example.com');

bool isCollegeUrl(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == collegeOrigin.host &&
    uri.port == 443 &&
    uri.userInfo.isEmpty;

/// The original website ID is retained in evidence. Local scope prevents
/// matching the same site ID across explicitly disconnected accounts.
String collegeProfile(String? pageKey) =>
    RegExp(r'^profile-[0-9]+:').stringMatch(pageKey ?? '') ?? '';

class CollegeException implements Exception {
  const CollegeException(this.message, {this.expired = false});
  final String message;
  final bool expired;
  @override
  String toString() => message;
}

class CollegeChoice {
  const CollegeChoice(this.target, this.label);
  final String target;
  final String label;
}

/// Stable subject choices and their stored links to collected pages.
typedef CollegeSubjectLink = ({String id, String name, String? pageKey});

class CollegeMonitor {
  const CollegeMonitor(
    this.choice, {
    required this.enabled,
    this.checkedAt,
    this.error,
  });
  final CollegeChoice choice;
  final bool enabled;
  final DateTime? checkedAt;
  final String? error;
}

class CollegeResource {
  const CollegeResource({
    required this.label,
    required this.url,
    required this.download,
  });
  final String label;
  final Uri url;
  final bool download;
}

class CollegeAssignment {
  const CollegeAssignment(
    this.id,
    this.title,
    this.subject,
    this.description,
    this.deadline, {
    this.deadlineTime,
  });
  final String id;
  final String title;
  final String? subject;
  final String description;
  final String? deadline;
  final String? deadlineTime;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'subject': subject,
    'description': description,
    'deadline': deadline,
    if (deadlineTime != null) 'deadline_time': deadlineTime,
  };

  factory CollegeAssignment.fromJson(Map<String, dynamic> j) =>
      CollegeAssignment(
        j['id'] as String,
        j['title'] as String,
        j['subject'] as String?,
        j['description'] as String,
        j['deadline'] as String?,
        deadlineTime: j['deadline_time'] as String?,
      );
}

class CollegePage {
  const CollegePage({
    required this.key,
    required this.url,
    required this.title,
    required this.description,
    this.subject,
    this.assignmentId,
    this.deadline,
    this.deadlineTime,
    this.resources = const [],
  });
  final String key;
  final Uri url;
  final String title;
  final String description;
  final String? subject;
  final String? assignmentId;
  final String? deadline;
  final String? deadlineTime;
  final List<CollegeResource> resources;

  String get taskContext => [
    if (subject != null) 'Предмет: $subject',
    if (assignmentId != null)
      'Призначене завдання: $title'
    else
      'Тема заняття: $title',
    if (deadline != null)
      'Явний термін: $deadline${deadlineTime == null ? '' : ' $deadlineTime'}',
    description,
  ].join('\n');
}

class CollegePageSummary {
  const CollegePageSummary({
    required this.title,
    required this.url,
    this.key,
    this.subject,
    this.deadline,
    this.assignmentId,
    required this.description,
    required this.resources,
    required this.files,
  });
  final String title;
  final String url;
  final String? key, subject;
  final String? deadline;
  final String? assignmentId;
  final String description;
  final List<String> resources;
  final List<String> files;
}
