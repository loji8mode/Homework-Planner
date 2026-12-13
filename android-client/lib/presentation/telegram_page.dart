import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:country_picker/country_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:phone_numbers_parser/phone_numbers_parser.dart';
import 'package:qr/qr.dart';
import 'package:provider/provider.dart';

import '../services/telegram_account.dart';
import '../services/telegram_collection.dart';
import 'app_controller.dart';
import 'sources_ui.dart';
import 'telegram_management_page.dart';

class TelegramAccountPage extends StatefulWidget {
  const TelegramAccountPage({
    super.key,
    required this.account,
    this.collection,
    this.advanced = false,
  });

  final TelegramAccount account;
  final TelegramCollection? collection;
  final bool advanced;

  @override
  State<TelegramAccountPage> createState() => _TelegramAccountPageState();
}

class _TelegramAccountPageState extends State<TelegramAccountPage> {
  bool _changeNumber = false;
  bool _screenProtected = false;
  bool _exportingMonitors = false;
  @override
  void initState() {
    super.initState();
    unawaited(_protect(true));
  }

  @override
  void dispose() {
    unawaited(_protect(false));
    super.dispose();
  }

  Future<void> _protect(bool enabled) async {
    try {
      await widget.account.storage.protectScreen(enabled);
      if (enabled && mounted) setState(() => _screenProtected = true);
    } on PlatformException {
      // Android manages this window flag independently from authentication.
    }
  }

  Future<void> _exportMonitors(TelegramCollection collection) async {
    setState(() => _exportingMonitors = true);
    try {
      final backup = await collection.inbox.exportMonitorSettings();
      if (!mounted) return;
      final location = await FilePicker.saveFile(
        fileName: 'homework-planner-telegram-monitors.json',
        bytes: Uint8List.fromList(utf8.encode(backup)),
        mimeType: 'application/json',
        dialogTitle: 'Save Telegram chat settings to a local folder',
      );
      if (!mounted || location == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            sourceText(
              context,
              'Telegram chat settings exported.',
              'Налаштування чатів Telegram експортовано.',
            ),
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            sourceText(
              context,
              'Could not export Telegram chat settings.',
              'Не вдалося експортувати налаштування чатів.',
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _exportingMonitors = false);
    }
  }

  Future<void> _openFragment(Uri uri) async {
    try {
      await const MethodChannel('homework_planner/telegram')
          .invokeMethod<void>('openFragment', uri.toString());
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              sourceText(
                context,
                'Could not open Fragment on this phone.',
                'Не вдалося відкрити Fragment на цьому телефоні.',
              ),
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.advanced
              ? sourceText(
                  context,
                  'Telegram advanced settings',
                  'Додаткові налаштування Telegram',
                )
              : sourceText(context, 'Sign in to Telegram', 'Вхід у Telegram'),
        ),
      ),
      body: ListenableBuilder(
        listenable: account,
        builder: (context, _) {
          final state = account.state;
          String tr(String en, String uk) => sourceText(context, en, uk);
          final status = switch (state) {
            TelegramAuth.missing => tr(
              'Add your Telegram API credentials to sign in.',
              'Для входу потрібні ключі застосунку Telegram. Їх можна додати в налаштуваннях API.',
            ),
            TelegramAuth.connecting => tr(
              'Connecting to Telegram…',
              'Підключення до Telegram…',
            ),
            TelegramAuth.phone => tr(
              'Enter your phone number with the country code.',
              'Введіть номер телефону з кодом країни.',
            ),
            TelegramAuth.code =>
              _changeNumber
                  ? tr(
                      'Enter the corrected phone number to request a new code.',
                      'Уточніть номер телефону, щоб запросити новий код.',
                    )
                  : tr(
                      'Telegram accepted the code request. Check the delivery method below. Delivery has not been confirmed.',
                      'Telegram прийняв запит на код. Перевірте вказаний спосіб отримання. Доставку коду ще не підтверджено.',
                    ),
            TelegramAuth.email => tr(
              'Telegram requires an email address for sign-in.',
              'Telegram запитує електронну адресу для входу.',
            ),
            TelegramAuth.emailCode => tr(
              'Enter the verification code from your email.',
              'Введіть код підтвердження з електронної пошти.',
            ),
            TelegramAuth.qr => tr(
              'In Telegram, open Settings → Devices → Link Desktop Device and scan the latest QR code.',
              'У Telegram відкрийте Налаштування → Пристрої → Підключити пристрій і відскануйте QR-код.',
            ),
            TelegramAuth.password => tr(
              'Enter your Telegram two-step verification password.',
              'Введіть пароль двоетапної перевірки Telegram.',
            ),
            TelegramAuth.ready => tr(
              'Signed in to Telegram.',
              'Ви увійшли в Telegram.',
            ),
            TelegramAuth.registration => tr(
              'Telegram requires an existing account for this sign-in. Register in the official Telegram app first.',
              'Для входу потрібен наявний акаунт Telegram. Створіть його в офіційному застосунку.',
            ),
            TelegramAuth.premiumPurchase => tr(
              'Telegram requested a purchase for this login attempt. This payment step is available through Telegram.',
              'Для цієї спроби входу Telegram запитує оплату. Це можна зробити в Telegram.',
            ),
            TelegramAuth.unsupported => tr(
              'This Telegram sign-in method is unavailable in Homework Planner.',
              'Цей спосіб входу в Telegram недоступний у планувальнику.',
            ),
            TelegramAuth.offline => tr(
              'Telegram is disconnected.',
              'Telegram відключено.',
            ),
          };
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (!widget.advanced) ...[
                Text(status, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                if (account.delivery case final delivery? when !_changeNumber)
                  Text(
                    tr(
                      delivery.method.instruction,
                      switch (delivery.method.name) {
                        'telegramMessage' => 'Перевірте службовий чат Telegram в офіційному застосунку.',
                        'sms' || 'smsWord' || 'smsPhrase' => 'Перевірте SMS.',
                        'email' => 'Перевірте електронну пошту.',
                        'voiceCall' ||
                        'flashCall' ||
                        'missedCall' => 'Перевірте вхідні дзвінки.',
                        'fragment' => 'Перевірте код у Fragment.',
                        _ => 'Перевірте сповіщення в офіційному Telegram.',
                      },
                    ),
                  ),
                if (account.codeNumberEnding case final ending?
                    when state == TelegramAuth.code && !_changeNumber)
                  Text(
                    tr(
                      'Requested for the number ending in $ending.',
                      'Запитано для номера, що закінчується на $ending.',
                    ),
                  ),
                if (account.error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      sourceText(context, error, switch (account
                          .lastAuthErrorCode) {
                        429 => 'Забагато спроб. Зачекайте, перш ніж повторити.',
                        400
                            when state == TelegramAuth.code ||
                                state == TelegramAuth.emailCode =>
                          'Код неправильний або його строк дії минув.',
                        400 when state == TelegramAuth.password =>
                          'Перевірте пароль і спробуйте ще раз.',
                        _ => 'Telegram не завершив дію. Перевірте введені дані або з’єднання.',
                      }),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (account.busy || state == TelegramAuth.connecting)
                  const LinearProgressIndicator(),
                if (state == TelegramAuth.offline)
                  OutlinedButton(
                    onPressed: account.busy ? null : account.connect,
                    child: Text(tr('Connect', 'Підключити')),
                  ),
                if (const {
                  TelegramAuth.phone,
                  TelegramAuth.code,
                  TelegramAuth.email,
                  TelegramAuth.emailCode,
                  TelegramAuth.password,
                }.contains(state))
                  if (state == TelegramAuth.phone ||
                      (state == TelegramAuth.code && _changeNumber))
                    _PhoneSignIn(
                      key: const ValueKey('telegram-phone-form'),
                      account: account,
                      onSubmitted: () {
                        if (mounted) setState(() => _changeNumber = false);
                      },
                    )
                  else
                    _SignInField(
                      key: ValueKey(state),
                      account: account,
                      state: state,
                    ),
                if ((state == TelegramAuth.code ||
                        state == TelegramAuth.emailCode) &&
                    !_changeNumber &&
                    account.canRequestAnotherCode)
                  TextButton(
                    onPressed: account.busy ? null : account.resendCode,
                    child: Text(
                      state == TelegramAuth.emailCode
                          ? tr(
                              'Request another email code',
                              'Запросити новий код на пошту',
                            )
                          : tr('Request another code', 'Запросити інший код'),
                    ),
                  ),
                if (account.fragmentUri case final uri? when !_changeNumber)
                  OutlinedButton(
                    onPressed: () => _openFragment(uri),
                    child: Text(
                      sourceText(context, 'Open Fragment', 'Відкрити Fragment'),
                    ),
                  ),
                if (state == TelegramAuth.code)
                  TextButton(
                    onPressed: account.busy
                        ? null
                        : () => setState(() => _changeNumber = !_changeNumber),
                    child: Text(
                      _changeNumber
                          ? tr('Back to code entry', 'Назад до введення коду')
                          : tr('Use a different number', 'Ввести інший номер'),
                    ),
                  ),
                if (state == TelegramAuth.phone || state == TelegramAuth.code)
                  TextButton.icon(
                    icon: const Icon(Icons.qr_code),
                    label: Text(
                      tr('Log in with QR code', 'Увійти за QR-кодом'),
                    ),
                    onPressed: account.busy || !_screenProtected
                        ? null
                        : account.requestQrSignIn,
                  ),
                if (state == TelegramAuth.qr) ...[
                  if (account.qrLink case final link?
                      when _screenProtected && !account.busy)
                    Center(child: _TelegramLoginQr(link: link)),
                  Text(
                    tr(
                      'Telegram refreshes this code automatically.',
                      'Telegram автоматично оновлює QR-код.',
                    ),
                  ),
                  TextButton(
                    onPressed: account.busy
                        ? null
                        : () => account.cancelAuthorization(restart: true),
                    child: Text(
                      tr('Return to login methods', 'Назад до способів входу'),
                    ),
                  ),
                ],
                if (state == TelegramAuth.ready)
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(tr('Done', 'Готово')),
                  )
                else if (account.configured &&
                    state != TelegramAuth.offline) ...[
                  if (state != TelegramAuth.phone &&
                      state != TelegramAuth.qr &&
                      state != TelegramAuth.connecting)
                    TextButton(
                      onPressed: account.busy
                          ? null
                          : () => account.cancelAuthorization(restart: true),
                      child: Text(
                        tr('Restart sign-in', 'Почати вхід спочатку'),
                      ),
                    ),
                  TextButton(
                    onPressed: account.busy
                        ? null
                        : () async {
                            await account.cancelAuthorization();
                            if (context.mounted && account.signedOut) {
                              Navigator.pop(context);
                            }
                          },
                    child: Text(tr('Cancel sign-in', 'Скасувати вхід')),
                  ),
                ],
              ],
              if (widget.advanced)
                ListTile(
                  leading: const Icon(Icons.attach_file),
                  title: Text(tr('Attachment limit', 'Обмеження вкладень')),
                  subtitle: Text(tr('20 MB per file', '20 МБ на файл')),
                ),
              if (account.authDiagnostic case final trace? when widget.advanced)
                ExpansionTile(
                  title: Text(tr('Sign-in diagnostics', 'Діагностика входу')),
                  children: [Text(trace)],
                ),
              const SizedBox(height: 12),
              if (widget.advanced || state == TelegramAuth.missing)
                OutlinedButton.icon(
                  icon: const Icon(Icons.key_outlined),
                  label: Text(
                    tr(
                      'Telegram API configuration',
                      'Налаштування API Telegram',
                    ),
                  ),
                  onPressed: account.busy || state == TelegramAuth.connecting
                      ? null
                      : () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  _TelegramApiPage(account: account),
                            ),
                          );
                        },
                ),
              if (widget.advanced && widget.collection != null) ...[
                if (!account.authorized && !account.busy)
                  SourceLink(
                    icon: Icons.storage_outlined,
                    title: tr(
                      'Historical collected data',
                      'Історія зібраних даних',
                    ),
                    onTap: () => openSourcePage(
                      context,
                      _HistoricalTelegramData(collection: widget.collection!),
                    ),
                  ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.download_outlined),
                  label: Text(
                    tr(
                      'Export Telegram chat settings',
                      'Експортувати налаштування чатів',
                    ),
                  ),
                  onPressed: _exportingMonitors
                      ? null
                      : () => _exportMonitors(widget.collection!),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _TelegramLoginQr extends StatefulWidget {
  const _TelegramLoginQr({required this.link});

  final String link;

  @override
  State<_TelegramLoginQr> createState() => _TelegramLoginQrState();
}

class _TelegramLoginQrState extends State<_TelegramLoginQr> {
  static const _usbPreview = bool.fromEnvironment(
    'HOMEWORK_PLANNER_QR_PREVIEW',
  );
  static const _channel = MethodChannel('homework_planner/telegram');
  final _boundary = GlobalKey();
  AppLifecycleListener? _lifecycle;
  int _generation = 0;
  bool _resumed = true;

  @override
  void initState() {
    super.initState();
    if (!_usbPreview) return;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _resumed = state == AppLifecycleState.resumed;
        if (_resumed) {
          _schedulePreview();
        } else {
          _generation++;
          unawaited(_clearPreview());
        }
      },
    );
    _schedulePreview();
  }

  @override
  void didUpdateWidget(covariant _TelegramLoginQr oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_usbPreview && oldWidget.link != widget.link) _schedulePreview();
  }

  void _schedulePreview() {
    final generation = ++_generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_publishPreview(generation));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _publishPreview(int generation) async {
    if (!mounted || !_resumed || generation != _generation) return;
    final boundary = _boundary.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return;
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null || !mounted || !_resumed || generation != _generation) {
        return;
      }
      await _channel.invokeMethod<void>(
        'publishQrPreview',
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } on PlatformException {
      // The ordinary in-app QR remains available if USB preview is unavailable.
    } finally {
      image.dispose();
    }
  }

  Future<void> _clearPreview() async {
    try {
      await _channel.invokeMethod<void>('clearQrPreview');
    } on PlatformException {
      // Android also expires the temporary copy.
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    if (_usbPreview) unawaited(_clearPreview());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = QrImage(
      QrCode(
        payload: QrPayload.fromString(widget.link),
        errorCorrectLevel: QrErrorCorrectLevel.medium,
      ),
    );
    return Semantics(
      label: 'Telegram sign-in QR code',
      child: RepaintBoundary(
        key: _boundary,
        child: CustomPaint(
          size: const Size.square(230),
          painter: _LoginQrPainter(image),
        ),
      ),
    );
  }
}

class _LoginQrPainter extends CustomPainter {
  const _LoginQrPainter(this.image);

  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final unit = size.shortestSide / (image.moduleCount + 8);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final black = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var row = 0; row < image.moduleCount; row++) {
      for (var column = 0; column < image.moduleCount; column++) {
        if (image.isDark(row, column)) {
          canvas.drawRect(
            Rect.fromLTWH((column + 4) * unit, (row + 4) * unit, unit, unit),
            black,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_LoginQrPainter oldDelegate) => oldDelegate.image != image;
}

class _PhoneSignIn extends StatefulWidget {
  const _PhoneSignIn({
    super.key,
    required this.account,
    required this.onSubmitted,
  });

  final TelegramAccount account;
  final VoidCallback onSubmitted;

  @override
  State<_PhoneSignIn> createState() => _PhoneSignInState();
}

class _PhoneSignInState extends State<_PhoneSignIn> {
  final _form = GlobalKey<FormState>();
  final _phone = TextEditingController();
  late Country _country;

  @override
  void initState() {
    super.initState();
    final region =
        WidgetsBinding.instance.platformDispatcher.locale.countryCode;
    _country = Country.tryParse(region ?? '') ?? Country.parse('UA');
  }

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  PhoneNumber? _number(String input) {
    final value = input.trim();
    if (value.isEmpty) return null;
    final iso = IsoCode.values
        .where((code) => code.name == _country.countryCode)
        .firstOrNull;
    try {
      final number = PhoneNumber.parse(value, callerCountry: iso);
      if (number.isValidLength()) return number;
      // Some number ranges are missing from the parser's national prefix
      // patterns. Try the trunk-prefix-free form only if the original length
      // was impossible, so significant leading zeros are preserved.
      if (iso != null && value.startsWith('0') && !value.startsWith('00')) {
        final national = PhoneNumber.parse(
          value.substring(1),
          destinationCountry: iso,
        );
        if (national.isValidLength()) return national;
      }
      return null;
    } on PhoneNumberException {
      return null;
    }
  }

  Future<void> _submit() async {
    if (widget.account.busy || !_form.currentState!.validate()) return;
    final value = _number(_phone.text)!.international;
    final account = widget.account;
    final onSubmitted = widget.onSubmitted;
    await account.requestPhoneCode(value);
    if (account.error != null) return;
    if (mounted) _phone.clear();
    onSubmitted();
  }

  void _selectCountry() => showCountryPicker(
    context: context,
    showPhoneCode: true,
    favorite: const ['UA'],
    onSelect: (country) {
      if (mounted) setState(() => _country = country);
    },
  );

  @override
  Widget build(BuildContext context) => Form(
    key: _form,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          onPressed: widget.account.busy ? null : _selectCountry,
          icon: const Icon(Icons.public),
          label: Text('${_country.countryCode == 'UA' ? sourceText(context, 'Ukraine', 'Україна') : _country.name} (+${_country.phoneCode})'),
        ),
        TextFormField(
          controller: _phone,
          decoration: InputDecoration(
            labelText: sourceText(context, 'Phone number', 'Номер телефону'),
            errorMaxLines: 4,
          ),
          enabled: !widget.account.busy,
          keyboardType: TextInputType.phone,
          enableIMEPersonalizedLearning: false,
          enableSuggestions: false,
          autocorrect: false,
          validator: (value) => _number(value ?? '') == null
              ? sourceText(
                  context,
                  'Enter a valid phone number for the selected country.',
                  'Введіть коректний номер для вибраної країни.',
                )
              : null,
          onFieldSubmitted: (_) => _submit(),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Text(
          sourceText(
              context,
              'Enter your local number or paste a number starting with +.',
              'Введіть місцевий номер або вставте номер, що починається з +.',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        FilledButton(
          onPressed: widget.account.busy ? null : _submit,
          child: Text(sourceText(context, 'Continue', 'Продовжити')),
        ),
      ],
    ),
  );
}

enum _ChatFilter { all, archived, selected }

class TelegramChatsPage extends StatefulWidget {
  const TelegramChatsPage({
    super.key,
    required this.account,
    required this.collection,
  });
  final TelegramAccount account;
  final TelegramCollection collection;

  @override
  State<TelegramChatsPage> createState() => _TelegramChatsPageState();
}

class _TelegramChatsPageState extends State<TelegramChatsPage> {
  _ChatFilter _filter = _ChatFilter.all;
  String _query = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.account.loadChats();
    });
  }

  Future<void> _set(Iterable<TelegramChat> list, bool enabled) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.collection.monitorVisible(list, enabled);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController?>();
    final account = widget.account;
    final collection = widget.collection;
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Telegram chats', 'Чати Telegram')),
        actions: [
          IconButton(
            tooltip: tr('Refresh chats', 'Оновити чати'),
            onPressed: () async {
              await account.loadChats();
              await collection.refresh();
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([account, collection]),
        builder: (context, _) {
          final monitors = {for (final m in collection.monitors) m.chatId: m};
          final selected = monitors.values.where((m) => m.enabled).length;
          final visible = account.chats
              .where(
                (chat) =>
                    chat.title.toLowerCase().contains(_query) &&
                    switch (_filter) {
                      _ChatFilter.all => true,
                      _ChatFilter.archived => account.archived(chat.id),
                      _ChatFilter.selected =>
                        monitors[chat.id]?.enabled == true,
                    },
              )
              .toList();
          final eligible = visible
              .where((chat) => chat.kind != 'Channel')
              .toList();
          final id = collection.accountId;
          return ListView(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
            children: [
              TextField(
                onChanged: (text) =>
                    setState(() => _query = text.trim().toLowerCase()),
                enableIMEPersonalizedLearning: false,
                decoration: InputDecoration(
                  labelText: tr('Search chats', 'Пошук чатів'),
                  prefixIcon: const Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final (filter, label) in [
                    (_ChatFilter.all, tr('All', 'Усі')),
                    (_ChatFilter.archived, tr('Archived', 'Архів')),
                    (_ChatFilter.selected, tr('Selected', 'Вибрані')),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: _filter == filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                ],
              ),
              Text(tr('Selected $selected', 'Вибрано $selected')),
              Wrap(
                spacing: 6,
                children: [
                  TextButton(
                    onPressed:
                        _saving ||
                            id == null ||
                            eligible.every(
                              (chat) => monitors[chat.id]?.enabled == true,
                            )
                        ? null
                        : () => _set(eligible, true),
                    child: Text(tr('Select visible', 'Вибрати видимі')),
                  ),
                  TextButton(
                    onPressed:
                        _saving ||
                            id == null ||
                            !eligible.any(
                              (chat) => monitors[chat.id]?.enabled == true,
                            )
                        ? null
                        : () => _set(eligible, false),
                    child: Text(
                      tr('Deselect visible', 'Зняти вибір із видимих'),
                    ),
                  ),
                ],
              ),
              if (account.busy || collection.syncing || _saving)
                const LinearProgressIndicator(),
              if (visible.isEmpty && !account.busy)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(tr('No matching chats', 'Чатів не знайдено')),
                ),
              for (final chat in visible)
                ListTile(
                  key: ValueKey('telegram-chat-${chat.id}'),
                  leading: CircleAvatar(
                    foregroundImage: chat.avatarPath == null
                        ? null
                        : FileImage(File(chat.avatarPath!)),
                    onForegroundImageError: chat.avatarPath == null
                        ? null
                        : (_, _) {},
                    child: Icon(
                      chat.kind == 'Private chat'
                          ? Icons.person_outline
                          : Icons.group_outlined,
                    ),
                  ),
                  title: Text(
                    chat.id == id
                        ? tr('Saved Messages', 'Збережене')
                        : chat.title,
                  ),
                  subtitle: Text(
                    chat.kind == 'Channel'
                        ? tr('Monitoring unavailable', 'Моніторинг недоступний')
                        : app
                                  ?.registry
                                  .byId[app
                                      .registry
                                      .mappings['telegram:tdlib:$id:${chat.id}']]
                                  ?.name ??
                              (monitors[chat.id]?.enabled == true
                                  ? tr(
                                      'Monitoring enabled',
                                      'Моніторинг увімкнено',
                                    )
                                  : tr(
                                      'Monitoring disabled',
                                      'Моніторинг вимкнено',
                                    )),
                  ),
                  trailing: Checkbox(
                    value: monitors[chat.id]?.enabled == true,
                    semanticLabel: chat.title,
                    onChanged: _saving || id == null || chat.kind == 'Channel'
                        ? null
                        : (value) => _set([chat], value == true),
                  ),
                  onTap: id == null
                      ? null
                      : () => openSourcePage(
                          context,
                          TelegramChatSettingsPage(
                            chat: chat,
                            collection: collection,
                          ),
                        ),
                ),
              if (account.hasMoreChats && account.authorized)
                TextButton(
                  onPressed: account.busy ? null : account.loadChats,
                  child: Text(tr('Load more chats', 'Завантажити ще чати')),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _SignInField extends StatefulWidget {
  const _SignInField({super.key, required this.account, required this.state});

  final TelegramAccount account;
  final TelegramAuth state;

  @override
  State<_SignInField> createState() => _SignInFieldState();
}

class _SignInFieldState extends State<_SignInField> {
  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    if (_input.text.isEmpty || widget.account.busy) return;
    final value = _input.text;
    _input.clear();
    unawaited(widget.account.submit(value));
  }

  @override
  Widget build(BuildContext context) {
    final (label, keyboard, masked) = switch (widget.state) {
      TelegramAuth.email => (
        sourceText(context, 'Email address', 'Електронна адреса'),
        TextInputType.emailAddress,
        false,
      ),
      TelegramAuth.password => (
        sourceText(
          context,
          'Two-step verification password',
          'Пароль двоетапної перевірки',
        ),
        TextInputType.visiblePassword,
        true,
      ),
      _ => (
        sourceText(context, 'Verification code', 'Код підтвердження'),
        TextInputType.text,
        true,
      ),
    };
    return Column(
      children: [
        TextField(
          controller: _input,
          enabled: !widget.account.busy,
          decoration: InputDecoration(labelText: label),
          keyboardType: keyboard,
          obscureText: masked,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          onSubmitted: (_) => _submit(),
        ),
        FilledButton(
          onPressed: widget.account.busy ? null : _submit,
          child: Text(sourceText(context, 'Continue', 'Продовжити')),
        ),
      ],
    );
  }
}

class _TelegramApiPage extends StatefulWidget {
  const _TelegramApiPage({required this.account});

  final TelegramAccount account;

  @override
  State<_TelegramApiPage> createState() => _TelegramApiPageState();
}

class _TelegramApiPageState extends State<_TelegramApiPage> {
  final _id = TextEditingController();
  final _hash = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _replace = false;
  bool _showHash = false;

  @override
  void dispose() {
    _id.dispose();
    _hash.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final account = widget.account;
    final id = _id.text;
    final hash = _hash.text;
    _id.clear();
    _hash.clear();
    await account.save(id, hash);
    if (!mounted) return;
    setState(() {
      _showHash = false;
      if (account.error == null) _replace = false;
    });
  }

  Future<void> _delete() async {
    final delete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          sourceText(
            context,
            'Delete Telegram credentials?',
            'Видалити ключі API Telegram?',
          ),
        ),
        content: Text(
          sourceText(
            context,
            'The keys and local Telegram session will be removed. Enter new keys to reconnect.',
            'Ключі й локальну сесію Telegram буде видалено. Для повторного підключення знадобляться ключі.',
          ),
        ),

        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(sourceText(context, 'Cancel', 'Скасувати')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(sourceText(context, 'Delete', 'Видалити')),
          ),
        ],
      ),
    );
    if (mounted && delete == true) await widget.account.delete();
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          sourceText(
            context,
            'Telegram API configuration',
            'Налаштування API Telegram',
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: account,
        builder: (context, _) => Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                sourceText(
                  context,
                  'In your browser, sign in at https://my.telegram.org and open API development tools. '
                      'Create an application there to obtain your own API ID and API hash.',
                  'У браузері увійдіть на https://my.telegram.org і відкрийте API development tools. '
                      'Створіть застосунок, щоб отримати власні API ID та API Hash.',
                ),
              ),

              const SizedBox(height: 12),
              if (account.configured && !_replace) ...[
                Text(
                  sourceText(
                    context,
                    'API credentials are saved on this phone.',
                    'Ключі API збережені на цьому телефоні.',
                  ),
                ),
                OutlinedButton(
                  onPressed: account.busy
                      ? null
                      : () => setState(() => _replace = true),
                  child: Text(
                    sourceText(
                      context,
                      'Replace credentials',
                      'Замінити ключі',
                    ),
                  ),
                ),
                TextButton(
                  onPressed: account.busy ? null : _delete,
                  child: Text(
                    sourceText(context, 'Delete credentials', 'Видалити ключі'),
                  ),
                ),
              ] else ...[
                if (_replace)
                  Text(
                    sourceText(
                      context,
                      'Saving replacements resets this app’s Telegram session and requires signing in again.',
                      'Заміна ключів завершує поточну сесію Telegram. Після цього потрібно знову увійти.',
                    ),
                  ),
                TextFormField(
                  controller: _id,
                  enabled: !account.busy,
                  decoration: const InputDecoration(labelText: 'API ID'),
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  enableIMEPersonalizedLearning: false,
                  validator: (value) =>
                      TelegramAccount.apiId(value ?? '') == null
                      ? sourceText(
                          context,
                          'Enter a positive numeric API ID.',
                          'Введіть додатний числовий API ID.',
                        )
                      : null,
                ),
                TextFormField(
                  controller: _hash,
                  enabled: !account.busy,
                  decoration: InputDecoration(
                    labelText: 'API Hash',
                    suffixIcon: IconButton(
                      tooltip: _showHash
                          ? sourceText(
                              context,
                              'Hide API hash',
                              'Приховати API Hash',
                            )
                          : sourceText(
                              context,
                              'Show API hash',
                              'Показати API Hash',
                            ),
                      onPressed: () => setState(() => _showHash = !_showHash),
                      icon: Icon(
                        _showHash ? Icons.visibility_off : Icons.visibility,
                      ),
                    ),
                  ),
                  obscureText: !_showHash,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  validator: (value) => TelegramAccount.validHash(value ?? '')
                      ? null
                      : sourceText(
                          context,
                          'Enter the 32-character hexadecimal API hash.',
                          'Введіть 32 шістнадцяткові символи API Hash.',
                        ),
                ),
                FilledButton(
                  onPressed: account.busy ? null : _save,
                  child: Text(
                    sourceText(context, 'Save credentials', 'Зберегти ключі'),
                  ),
                ),
                if (_replace)
                  TextButton(
                    onPressed: account.busy
                        ? null
                        : () {
                            _id.clear();
                            _hash.clear();
                            setState(() {
                              _replace = false;
                              _showHash = false;
                            });
                          },
                    child: Text(
                      sourceText(
                        context,
                        'Cancel replacement',
                        'Скасувати заміну',
                      ),
                    ),
                  ),
              ],
              if (account.error case final error?)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HistoricalTelegramData extends StatefulWidget {
  const _HistoricalTelegramData({required this.collection});
  final TelegramCollection collection;

  @override
  State<_HistoricalTelegramData> createState() =>
      _HistoricalTelegramDataState();
}

class _HistoricalTelegramDataState extends State<_HistoricalTelegramData> {
  late Future<Map<int, int>> _accounts = widget.collection.inbox
      .historicalAccounts(widget.collection.accountId);
  bool _working = false;

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Historical collected data', 'Історія зібраних даних')),
      ),
      body: FutureBuilder(
        future: _accounts,
        builder: (context, snapshot) {
          final entries = (snapshot.data ?? {}).entries.toList();
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                tr(
                  'Data from previously connected accounts stored on this phone.',
                  'Дані раніше підключених акаунтів, збережені на цьому телефоні.',
                ),
              ),
              if (_working || !snapshot.hasData)
                const LinearProgressIndicator(),
              if (entries.isEmpty && snapshot.hasData)
                Text(
                  tr(
                    'No historical messages',
                    'Немає повідомлень із попередніх акаунтів',
                  ),
                ),
              for (final (number, item) in entries.indexed)
                ListTile(
                  leading: const Icon(Icons.history),
                  title: Text(
                    tr(
                      'Previous account ${number + 1}',
                      'Попередній акаунт ${number + 1}',
                    ),
                  ),
                  subtitle: Text(
                    tr(
                      'Collected messages ${item.value}',
                      'Зібрано повідомлень ${item.value}',
                    ),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: tr(
                      'Delete unused messages',
                      'Видалити невикористані повідомлення',
                    ),
                    onPressed: _working
                        ? null
                        : () async {
                            final label = tr(
                              'Delete unused messages',
                              'Видалити невикористані повідомлення',
                            );
                            if (!await confirmSourceAction(
                                  context,
                                  label,
                                  tr(
                                    'Remove messages from this account that are not linked to homework? Homework and evaluation history will stay.',
                                    'Видалити повідомлення цього акаунта, які не пов’язані із завданнями? Завдання й історія оцінювання залишаться.',
                                  ),
                                  label,
                                ) ||
                                !mounted ||
                                widget.collection.account.authorized) {
                              return;
                            }
                            setState(() => _working = true);
                            try {
                              await widget.collection.inbox
                                  .clearHistoricalMessages(item.key);
                            } finally {
                              if (mounted) {
                                setState(() {
                                  _working = false;
                                  _accounts = widget.collection.inbox
                                      .historicalAccounts(
                                        widget.collection.accountId,
                                      );
                                });
                              }
                            }
                          },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
