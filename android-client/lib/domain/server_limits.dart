/// Constants of the PC API v1. Source of truth: pc_server/docs/API.md,
/// pc_server/schemas/request.schema.json and src/processing/RequestValidator.cpp.
///
/// IMPORTANT: the server measures every size limit in UTF-8 *bytes*
/// (std::string::size()), not in characters. A Cyrillic letter is 2 bytes.
abstract final class ServerLimits {
  static const String protocolVersion = '1.0.0';
  static const String attachmentProtocolVersion = '1.1.0';
  static const int maxTextBytes = 4000; // telegram_messages[].text
  static const int maxContentBytes = 20000; // website_pages[].content
  static const int maxMessages = 500;
  static const int maxPages = 100;
  static const int publicMaxPagesPerRequest = 8;
  static const int maxSubjectHints = 50;
  static const int maxRequestBytes = 2 * 1024 * 1024;
}
