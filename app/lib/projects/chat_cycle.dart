/// Legacy 5-hour auto-refresh duration constant kept only for source-level
/// compatibility with existing tests and metadata helpers. Automatic session
/// rollover has been removed so conversations stay open until the user starts
/// a new chat explicitly.
const chatCycleLength = Duration(hours: 5);

DateTime? _time(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toUtc() : null;

/// Reads historical cycle/creation timestamps from persisted chat JSON without
/// modifying legacy files.
DateTime? chatCycleStartedAt(Map<String, dynamic> chat) {
  final messages = chat['messages'];
  if (messages is! List) return null;
  final users = messages.whereType<Map>().where((m) => m['role'] == 'user');
  if (users.isEmpty) return null;
  final explicit = _time(chat['cycleStartedAt']);
  if (explicit != null) return explicit;
  final first = users.first;
  return _time(first['createdAt']) ??
      _time(first['created']) ??
      _time(chat['createdAt']) ??
      _time(chat['created']) ??
      _time(chat['updated']);
}

/// Always returns `false`: automatic 5-hour chat rollover has been removed.
/// Historical JSON containing `cycleStartedAt` / `lastActiveAt` continues to
/// load seamlessly without resetting the conversation.
bool chatCycleExpired(
  Map<String, dynamic> chat,
  DateTime now, {
  bool generating = false,
}) => false;

/// Last user/assistant activity timestamp persisted for active chats.
DateTime? chatLastActiveAt(Map<String, dynamic> chat) =>
    _time(chat['lastActiveAt']) ?? _time(chat['cycleStartedAt']);

/// Always returns `false`: automatic 5-hour chat refresh on restore/resume has
/// been removed so existing conversations remain active until manually reset.
bool chatAutoRefreshExpired(
  Map<String, dynamic> chat,
  DateTime now, {
  bool generating = false,
}) => false;
