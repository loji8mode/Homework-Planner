import '../data/sources/telegram_client.dart';

enum TelegramDeliveryMethod {
  telegramMessage('Telegram in-app message'),
  sms('SMS code'),
  smsWord('SMS word'),
  smsPhrase('SMS phrase'),
  voiceCall('Voice call'),
  flashCall('Flash call'),
  missedCall('Missed call'),
  fragment('Fragment'),
  firebaseAndroid('Firebase SMS (Android)'),
  firebaseIos('Firebase SMS (iOS)'),
  email('Email'),
  unknown('Unrecognized delivery method');

  const TelegramDeliveryMethod(this.label);
  final String label;

  String get tdlibType => switch (this) {
    voiceCall => 'authenticationCodeTypeCall',
    email => 'emailAddressAuthenticationCodeInfo',
    unknown => 'unknown',
    _ => 'authenticationCodeType${name[0].toUpperCase()}${name.substring(1)}',
  };

  static TelegramDeliveryMethod? parse(Object? data) {
    if (data == null) return null;
    return switch (data is TelegramJson ? data['@type'] : null) {
      'authenticationCodeTypeTelegramMessage' => telegramMessage,
      'authenticationCodeTypeSms' => sms,
      'authenticationCodeTypeSmsWord' => smsWord,
      'authenticationCodeTypeSmsPhrase' => smsPhrase,
      'authenticationCodeTypeCall' => voiceCall,
      'authenticationCodeTypeFlashCall' => flashCall,
      'authenticationCodeTypeMissedCall' => missedCall,
      'authenticationCodeTypeFragment' => fragment,
      'authenticationCodeTypeFirebaseAndroid' => firebaseAndroid,
      'authenticationCodeTypeFirebaseIos' => firebaseIos,
      _ => unknown,
    };
  }

  String get instruction => switch (this) {
    telegramMessage => 'Check the Telegram service chat in the official app where you’re already signed in.',
    sms => 'Enter the code from your text messages.',
    smsWord => 'Enter the word from your text messages.',
    smsPhrase => 'Enter the full phrase from your text messages.',
    voiceCall => 'Answer the call and enter the code read aloud.',
    flashCall => 'Enter the phone number that called you.',
    missedCall =>
      'Enter the requested last digits of the number that called you.',
    fragment => 'Open Fragment to retrieve the code for this request.',
    firebaseAndroid || firebaseIos =>
      'Telegram reserved this delivery method for its official app.',
    email => 'Enter the code from the email Telegram selected.',
    unknown => 'Telegram reported an unrecognized delivery method.',
  };
}

class TelegramAuthDelivery {
  const TelegramAuthDelivery({
    required this.method,
    this.next,
    this.timeoutSeconds,
    this.codeLength,
  });

  factory TelegramAuthDelivery.phone(TelegramJson? info) {
    final type = info?['type'];
    return TelegramAuthDelivery(
      method:
          TelegramDeliveryMethod.parse(type) ?? TelegramDeliveryMethod.unknown,
      next: TelegramDeliveryMethod.parse(info?['next_type']),
      timeoutSeconds: _nonnegative(info?['timeout']),
      codeLength: _nonnegative(type is TelegramJson ? type['length'] : null),
    );
  }

  factory TelegramAuthDelivery.email(TelegramJson? info) =>
      TelegramAuthDelivery(
        method: TelegramDeliveryMethod.email,
        codeLength: _nonnegative(info?['length']),
      );

  final TelegramDeliveryMethod method;
  final TelegramDeliveryMethod? next;
  final int? timeoutSeconds;
  final int? codeLength;

  String get diagnostic =>
      'type=${method.tdlibType} next_type=${next?.tdlibType ?? 'none'} '
      'timeout=${timeoutSeconds ?? 'none'} length=${codeLength ?? 'none'}';

  static int? _nonnegative(Object? value) =>
      value is int && value >= 0 && value <= 0x7fffffff ? value : null;
}
