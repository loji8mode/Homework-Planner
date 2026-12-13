import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../domain/college.dart';
import '../domain/source_connection.dart';
import '../services/college_service.dart';
import 'academic_editors.dart';
import 'app_controller.dart';
import 'found_assignments_page.dart';
import 'settings_page.dart';
import 'sources_ui.dart';

class CollegeSourcesPage extends StatefulWidget {
  const CollegeSourcesPage({
    super.key,
    required this.service,
    this.startAuth = false,
  });
  final CollegeService service;
  final bool startAuth;

  @override
  State<CollegeSourcesPage> createState() => _CollegeSourcesPageState();
}

class _CollegeSourcesPageState extends State<CollegeSourcesPage> {
  String? _summary;
  CollegeService get _service => widget.service;

  @override
  void initState() {
    super.initState();
    if (widget.startAuth) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _service.status != SourceConnection.connected) _signIn();
      });
    }
  }

  Future<void> _signIn() async {
    final done = await openSourcePage<bool>(context, const CollegeSignInPage());
    if (done == true && mounted) await _service.probe(afterSignIn: true);
  }

  Future<void> _refresh(AppController app) async {
    if (_service.working || app.syncing) return;
    setState(() => _summary = null);
    try {
      final result = await _service.refresh();
      await app.reload();
      if (!mounted) return;
      setState(
        () => _summary = sourceText(
          context,
          'Checked ${result.pages} materials · ${result.changed} new or updated · ${result.files} files downloaded',
          'Перевірено матеріалів ${result.pages} · нових або змінених ${result.changed} · завантажено файлів ${result.files}',
        ),
      );
      if (_service.status == SourceConnection.connected) {
        await app.syncNow();
      }
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _summary = sourceText(
          context,
          'Could not update the college website.',
          'Не вдалося оновити дані сайту коледжу.',
        ),
      );
    }
  }

  Future<void> _logout(AppController app) async {
    final action = sourceText(context, 'Log out', 'Вийти з акаунта');
    if (!await confirmSourceAction(
          context,
          action,
          sourceText(
            context,
            'Disconnect the college website on this phone? Your homework stays available.',
            'Відключити сайт коледжу на цьому телефоні? Збережені завдання залишаться доступними.',
          ),
          action,
        ) ||
        !mounted ||
        app.syncing) {
      return;
    }
    setState(() => _summary = null);
    await _service.logout();
    await app.reload();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(title: Text(tr('College website', 'Сайт коледжу'))),
      body: ListenableBuilder(
        listenable: _service,
        builder: (context, _) {
          final state = _service.status;
          final connected =
              state == SourceConnection.connected ||
              state == SourceConnection.synchronizing;
          final busy = _service.working || app.syncing;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SourceHeading(
                        title: tr('College website', 'Сайт коледжу'),
                        icon: Icons.school_outlined,
                        status: state,
                        detail: collegeOrigin.host,
                      ),
                      if (_service.lastSuccessfulSync != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            sourceDate(context, _service.lastSuccessfulSync),
                          ),
                        ),
                      if (busy) ...[
                        const SizedBox(height: 8),
                        const LinearProgressIndicator(),
                        Text(
                          app.syncing
                              ? tr(
                                  'Processing collected materials…',
                                  'Обробляємо зібрані матеріали…',
                                )
                              : tr(
                                  'Checking the college website…',
                                  'Перевіряємо сайт коледжу…',
                                ),
                        ),
                      ],
                      if (_summary case final text?)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(text),
                        ),
                      if (_service.lastRefresh?.notices.isNotEmpty == true)
                        Text(
                          tr(
                            'Some materials or attachments could not be updated.',
                            'Деякі матеріали або вкладення не вдалося оновити.',
                          ),
                        ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: busy
                            ? null
                            : (connected ? () => _refresh(app) : _signIn),
                        icon: Icon(connected ? Icons.sync : Icons.login),
                        label: Text(
                          connected
                              ? tr(
                                  'Sync selected courses',
                                  'Синхронізувати вибрані курси',
                                )
                              : tr('Connect', 'Підключити'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SourceLink(
                icon: Icons.menu_book_outlined,
                title: tr('Courses and subjects', 'Предмети та курси'),
                onTap: !connected || busy
                    ? null
                    : () => openSourcePage(
                        context,
                        _CollegeCatalog(service: _service),
                      ),
              ),
              SourceLink(
                icon: Icons.folder_open_outlined,
                title: tr('Collected materials', 'Зібрані матеріали'),
                onTap: !connected
                    ? null
                    : () => openSourcePage(
                        context,
                        _CollegeMaterials(service: _service),
                      ),
              ),
              SourceLink(
                icon: Icons.playlist_add_check,
                title: tr('Found assignments', 'Знайдені завдання'),
                onTap: () => openSourcePage(
                  context,
                  const FoundAssignmentsPage(
                    initialSource: AssignmentSource.college,
                  ),
                ),
              ),
              SourceLink(
                icon: Icons.tune,
                title: tr('Processing mode', 'Спосіб обробки'),
                onTap: _service.detection == null
                    ? null
                    : () => openSourcePage(
                        context,
                        _CollegeProcessing(service: _service),
                      ),
              ),
              SourceLink(
                icon: Icons.label_outline,
                title: tr('Subject mappings', 'Відповідність предметів'),
                onTap: !connected || app.academicStore == null
                    ? null
                    : () => openSourcePage(
                        context,
                        _CollegeMappings(service: _service),
                      ),
              ),
              if (connected)
                ListTile(
                  leading: const Icon(Icons.refresh),
                  title: Text(tr('Refresh catalog', 'Оновити каталог')),
                  onTap: busy
                      ? null
                      : () => openSourcePage(
                          context,
                          _CollegeCatalog(service: _service),
                        ),
                ),
              if (connected ||
                  _service.lastSuccessfulSync != null ||
                  state == SourceConnection.expired)
                ListTile(
                  leading: const Icon(Icons.logout),
                  title: Text(tr('Log out', 'Вийти з акаунта')),
                  onTap: busy ? null : () => _logout(app),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _CollegeCatalog extends StatefulWidget {
  const _CollegeCatalog({required this.service, this.parent});
  final CollegeService service;
  final CollegeChoice? parent;

  @override
  State<_CollegeCatalog> createState() => _CollegeCatalogState();
}

class _CollegeCatalogState extends State<_CollegeCatalog> {
  late Future<List<CollegeChoice>> _catalog = _getCatalog();
  String _query = '';
  bool _selected = false;
  bool _saving = false;
  late Future<List<CollegeMonitor>> _monitors = widget.service.repository
      .monitors();

  Future<List<CollegeChoice>> _getCatalog() => widget.parent == null
      ? widget.service.catalog()
      : widget.service.browse(widget.parent!);

  Future<void> _change(List<CollegeChoice> choices, bool enabled) async {
    setState(() => _saving = true);
    try {
      for (final choice in choices) {
        if (enabled) {
          await widget.service.repository.monitor(choice);
        } else {
          await widget.service.repository.setEnabled(choice.target, false);
        }
      }
      if (!mounted) return;
      final app = context.read<AppController>();
      await app.reload();
    } finally {
      if (mounted) {
        setState(() {
          _monitors = widget.service.repository.monitors();
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.parent?.label ??
              tr('Courses and subjects', 'Предмети та курси'),
        ),
        actions: [
          IconButton(
            tooltip: tr('Refresh catalog', 'Оновити каталог'),
            icon: const Icon(Icons.refresh),
            onPressed: _saving
                ? null
                : () => setState(() => _catalog = _getCatalog()),
          ),
        ],
      ),
      body: FutureBuilder(
        future: _catalog,
        builder: (context, catalog) => FutureBuilder(
          future: _monitors,
          builder: (context, monitoring) {
            final monitored = {
              for (final m in monitoring.data ?? <CollegeMonitor>[])
                if (m.enabled) m.choice.target: m,
            };
            final choices = {
              for (final c in catalog.data ?? <CollegeChoice>[]) c.target: c,
              if (widget.parent == null && _selected)
                for (final link in monitored.values)
                  link.choice.target: link.choice,
            };
            final results = choices.values
                .where(
                  (choice) =>
                      (!_selected || monitored.containsKey(choice.target)) &&
                      choice.label.toLowerCase().contains(_query),
                )
                .toList();
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                TextField(
                  onChanged: (value) =>
                      setState(() => _query = value.toLowerCase().trim()),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    labelText: tr('Search courses', 'Пошук курсів'),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      label: Text(tr('Selected only', 'Лише вибрані')),
                      selected: _selected,
                      onSelected: (value) => setState(() => _selected = value),
                    ),
                    Text(
                      tr(
                        'Selected ${monitored.length}',
                        'Вибрано ${monitored.length}',
                      ),
                    ),
                  ],
                ),
                Wrap(
                  children: [
                    TextButton(
                      onPressed:
                          _saving ||
                              results.every(
                                (c) => monitored.containsKey(c.target),
                              )
                          ? null
                          : () => _change(results, true),
                      child: Text(tr('Select visible', 'Вибрати видимі')),
                    ),
                    TextButton(
                      onPressed:
                          _saving ||
                              !results.any(
                                (c) => monitored.containsKey(c.target),
                              )
                          ? null
                          : () => _change(results, false),
                      child: Text(
                        tr('Deselect visible', 'Зняти вибір із видимих'),
                      ),
                    ),
                  ],
                ),
                if (catalog.connectionState == ConnectionState.waiting ||
                    _saving)
                  const LinearProgressIndicator(),
                if (catalog.hasError)
                  Text(
                    tr(
                      'The catalog is unavailable. Refresh or check your college sign-in.',
                      'Каталог недоступний. Оновіть його або перевірте вхід на сайт коледжу.',
                    ),
                  ),
                if (catalog.hasData && results.isEmpty)
                  Text(tr('No matching courses', 'Курсів не знайдено')),
                for (final choice in results)
                  ListTile(
                    key: ValueKey('college-monitor-${choice.target}'),
                    leading: Icon(
                      _canBrowse(choice)
                          ? Icons.folder_outlined
                          : Icons.menu_book_outlined,
                    ),
                    title: Text(_choiceLabel(context, choice)),
                    subtitle: _canBrowse(choice)
                        ? Text(tr('Browse sections', 'Переглянути розділи'))
                        : null,
                    trailing: Checkbox(
                      value: monitored.containsKey(choice.target),
                      semanticLabel: choice.label,
                      onChanged: _saving
                          ? null
                          : (value) => _change([choice], value == true),
                    ),
                    onTap: _saving || !_canBrowse(choice)
                        ? null
                        : () async {
                            await openSourcePage(
                              context,
                              _CollegeCatalog(
                                service: widget.service,
                                parent: choice,
                              ),
                            );
                            if (mounted) {
                              setState(
                                () => _monitors = widget.service.repository
                                    .monitors(),
                              );
                            }
                          },
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  bool _canBrowse(CollegeChoice choice) =>
      choice.target.startsWith('/ebook/') || choice.target.startsWith('/plan/');
}

String _choiceLabel(BuildContext context, CollegeChoice choice) {
  if (choice.target == 'assigned' && choice.label == 'All assigned work') {
    return sourceText(context, choice.label, 'Усі призначені завдання');
  }
  const prefix = 'Assigned work · ';
  if (choice.label.startsWith(prefix)) {
    final name = choice.label.substring(prefix.length);
    return sourceText(context, choice.label, 'Призначені завдання · $name');
  }
  return choice.label;
}

class _CollegeMappings extends StatelessWidget {
  const _CollegeMappings({required this.service});
  final CollegeService service;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Subject mappings', 'Відповідність предметів')),
      ),
      body: FutureBuilder(
        future: service.repository.monitors(),
        builder: (context, snapshot) {
          final choices = (snapshot.data ?? <CollegeMonitor>[])
              .where((m) => m.enabled)
              .toList();
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (!snapshot.hasData) const LinearProgressIndicator(),
              if (snapshot.hasData && choices.isEmpty)
                Text(tr('Select courses first', 'Спочатку виберіть курси')),
              for (final monitor in choices)
                FutureBuilder<String>(
                  future: service.repository.mappingKey(monitor.choice.target),
                  builder: (context, key) {
                    final scope = key.data;
                    final id = app.registry.mappings[scope];
                    final exact = app.registry.byId[id];
                    final label = monitor.choice.label.replaceFirst(
                      'Assigned work · ',
                      '',
                    );
                    final suggestion = monitor.choice.target == 'assigned'
                        ? null
                        : app.registry.match(label);
                    return SourceLink(
                      icon: Icons.label_outline,
                      title: _choiceLabel(context, monitor.choice),
                      detail:
                          exact?.name ??
                          (suggestion == null
                              ? tr('Unmapped', 'Без відповідності')
                              : tr(
                                  'Suggested · ${suggestion.name}',
                                  'Рекомендовано · ${suggestion.name}',
                                )),
                      onTap: scope == null
                          ? null
                          : () async {
                              final choice = await chooseAcademicSubject(
                                context,
                                selected: id ?? suggestion?.id,
                              );
                              if (choice != null && context.mounted) {
                                await app.mapSourceSubject(scope, choice.id);
                              }
                            },
                    );
                  },
                ),
              SourceLink(
                icon: Icons.library_books_outlined,
                title: tr('Subject registry', 'Список предметів'),
                onTap: () => openSourcePage(
                  context,
                  Scaffold(
                    appBar: AppBar(
                      title: Text(tr('Subject registry', 'Список предметів')),
                    ),
                    body: const AcademicSubjectsPanel(),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CollegeMaterials extends StatefulWidget {
  const _CollegeMaterials({required this.service});
  final CollegeService service;

  @override
  State<_CollegeMaterials> createState() => _CollegeMaterialsState();
}

class _CollegeMaterialsState extends State<_CollegeMaterials> {
  late final _list = _load();
  String _query = '';
  bool _deadlines = false;

  Future<List<(CollegeMonitor, CollegePageSummary)>> _load() async => [
    for (final monitor in await widget.service.repository.monitors())
      for (final page in await widget.service.repository.pages(
        monitor.choice.target,
      ))
        (monitor, page),
  ];

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Collected materials', 'Зібрані матеріали')),
      ),
      body: FutureBuilder(
        future: _list,
        builder: (context, snapshot) {
          final app = context.watch<AppController>();
          final pages = (snapshot.data ?? []).where(
            (row) =>
                (!_deadlines || row.$2.deadline != null) &&
                '${row.$2.title} ${row.$1.choice.label}'.toLowerCase().contains(
                  _query,
                ),
          );
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextField(
                onChanged: (query) =>
                    setState(() => _query = query.toLowerCase().trim()),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  labelText: tr('Search materials', 'Пошук матеріалів'),
                ),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilterChip(
                  label: Text(tr('Has deadline', 'Є дедлайн')),
                  selected: _deadlines,
                  onSelected: (value) => setState(() => _deadlines = value),
                ),
              ),
              if (snapshot.connectionState == ConnectionState.waiting)
                const LinearProgressIndicator(),
              if (snapshot.hasError)
                Text(
                  tr(
                    'Could not load materials',
                    'Не вдалося завантажити матеріали',
                  ),
                ),
              if (snapshot.hasData && pages.isEmpty)
                Text(tr('No matching materials', 'Матеріалів не знайдено')),
              for (final (monitor, page) in pages)
                Builder(
                  builder: (context) {
                    final task = app.tasks
                        .where(
                          (task) => task.sources.any(
                            (s) =>
                                s.siteId == collegeOrigin.host &&
                                s.pageKey == page.key,
                          ),
                        )
                        .firstOrNull;
                    final mapped = app.registry.match(
                      page.subject,
                      sources: ['website:${collegeOrigin.host}:${page.key}'],
                    );
                    return Card(
                      child: SourceLink(
                        icon: Icons.description_outlined,
                        title: page.title,
                        detail: [
                          _choiceLabel(context, monitor.choice),
                          if (mapped != null) mapped.name,
                          if (page.deadline != null) sourceDeadline(context, page.deadline!),
                          if (page.files.isNotEmpty)
                            tr(
                              'Attachments ${page.files.length}',
                              'Вкладення ${page.files.length}',
                            ),
                          if (task != null)
                            tr('Homework saved', 'Завдання збережено'),
                        ].join(' · '),
                        onTap: () => openSourcePage(
                          context,
                          _CollegeMaterialDetails(
                            page: page,
                            relatedHomework: task?.title,
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          );
        },
      ),
    );
  }
}

class _CollegeMaterialDetails extends StatelessWidget {
  const _CollegeMaterialDetails({required this.page, this.relatedHomework});
  final CollegePageSummary page;
  final String? relatedHomework;

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    final uri = Uri.tryParse(page.url);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Collected material', 'Зібраний матеріал')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(page.title, style: Theme.of(context).textTheme.titleLarge),
          if (page.deadline case final date?)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event),
              title: Text(tr('Deadline', 'Дедлайн')),
              subtitle: Text(date),
            ),
          if (relatedHomework case final task?)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.task_alt),
              title: Text(tr('Related homework', 'Пов’язане завдання')),
              subtitle: Text(task),
            ),
          if (page.description.isNotEmpty) SelectableText(page.description),
          for (final file in page.files)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.attach_file),
              title: Text(file),
            ),
          for (final resource in page.resources) SelectableText(resource),
          if (uri != null && isCollegeUrl(uri))
            FilledButton.tonalIcon(
              onPressed: () =>
                  openSourcePage(context, CollegeSignInPage(material: uri)),
              icon: const Icon(Icons.open_in_browser),
              label: Text(
                tr('Open original material', 'Відкрити матеріал на сайті'),
              ),
            ),
        ],
      ),
    );
  }
}

class _CollegeProcessing extends StatefulWidget {
  const _CollegeProcessing({required this.service});
  final CollegeService service;
  @override
  State<_CollegeProcessing> createState() => _CollegeProcessingState();
}

class _CollegeProcessingState extends State<_CollegeProcessing> {
  late Future<bool> _consent = widget.service.detection!.aiConsent();
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(title: Text(tr('Homework processing', 'Обробка завдань'))),
      body: FutureBuilder(
        future: _consent,
        builder: (context, snapshot) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!snapshot.hasData || _saving) const LinearProgressIndicator(),
            if (snapshot.hasData)
              SwitchListTile(
                title: Text(tr('Allow AI to check course materials', 'Дозволити ШІ перевіряти матеріали курсів')),
                subtitle: Text(tr(
                  'The app reads assigned work directly from LCloud. Turn this on only if you are permitted to send eligible course text to the homework processing service. Your sign-in details stay on this device.',
                  'Завдання зі списку LCloud застосунок зчитує безпосередньо. Увімкніть цей параметр, якщо маєте дозвіл передавати текст матеріалів сервісу обробки. Дані для входу залишаються на пристрої.',
                )),
                value: snapshot.data!,
                onChanged: _saving || app.syncing ? null : (value) async {
                  setState(() => _saving = true);
                  try {
                    await widget.service.detection!.setAiConsent(value);
                  } finally {
                    if (mounted) {
                      setState(() {
                        _consent = widget.service.detection!.aiConsent();
                        _saving = false;
                      });
                    }
                  }
                },
              ),
            SourceLink(icon: Icons.sync, title: tr('Synchronization', 'Синхронізація'),
              onTap: () => openSynchronizationSettings(context)),
          ],
        ),
      ),
    );
  }
}

class CollegeSignInPage extends StatefulWidget {
  const CollegeSignInPage({super.key, this.material});
  final Uri? material;
  @override
  State<CollegeSignInPage> createState() => _CollegeSignInPageState();
}

class _CollegeSignInPageState extends State<CollegeSignInPage> {
  MethodChannel? _view;
  bool _loading = true;
  bool _failed = false;
  bool _passwordVisible = false;

  @override
  void dispose() {
    _view?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.material == null
              ? tr('College sign-in', 'Вхід на сайт коледжу')
              : collegeOrigin.host,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Done', 'Готово')),
          ),
        ],
      ),
      body: Column(
        children: [
          if (widget.material == null)
            ListTile(
              title: Text(collegeOrigin.host),
              subtitle: Text(
                tr(
                  'Enter your login and password on the college website.',
                  'Введіть логін і пароль у формі сайту коледжу.',
                ),
              ),
              trailing: IconButton(
                tooltip: _passwordVisible
                    ? tr('Hide password', 'Приховати пароль')
                    : tr('Show password', 'Показати пароль'),
                onPressed: _view == null
                    ? null
                    : () async {
                        final visible = await _view?.invokeMethod<bool>(
                          'togglePassword',
                        );
                        if (visible != null && mounted) {
                          setState(() => _passwordVisible = visible);
                        }
                      },
                icon: Icon(
                  _passwordVisible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
              ),
            ),
          if (_loading) const LinearProgressIndicator(),
          if (_failed)
            ListTile(
              title: Text(
                tr('The site could not load', 'Не вдалося завантажити сайт'),
              ),
              trailing: IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: tr('Retry', 'Повторити'),
                onPressed: () => _view?.invokeMethod<void>('reload'),
              ),
            ),
          Expanded(
            child: AndroidView(
              viewType: 'homework_planner/college_login',
              creationParams: widget.material?.toString(),
              creationParamsCodec: const StandardMessageCodec(),
              onPlatformViewCreated: (id) {
                _view = MethodChannel('homework_planner/college_view/$id')
                  ..setMethodCallHandler((call) async {
                    if (!mounted) return;
                    setState(() {
                      _loading = call.method == 'loading';
                      _failed = call.method == 'error';
                    });
                  });
              },
            ),
          ),
        ],
      ),
    );
  }
}
