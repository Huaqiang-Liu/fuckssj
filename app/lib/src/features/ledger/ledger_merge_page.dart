import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../../data/ledger_merge_service.dart';
import '../../data/ledger_repository.dart';

class LedgerMergePage extends StatefulWidget {
  LedgerMergePage({
    super.key,
    required this.target,
    LedgerMergeService? service,
  }) : service = service ?? LedgerMergeService();

  final LedgerInfo target;
  final LedgerMergeService service;

  @override
  State<LedgerMergePage> createState() => _LedgerMergePageState();
}

class _LedgerMergePageState extends State<LedgerMergePage> {
  static final _dateFormat = DateFormat('yyyy-MM-dd');

  LedgerMergeSource? _source;
  LedgerMergeBounds _targetBounds = const LedgerMergeBounds.empty();
  LedgerMergeBounds _sourceBounds = const LedgerMergeBounds.empty();
  DateTime? _targetStart;
  DateTime? _targetEnd;
  DateTime? _sourceStart;
  DateTime? _sourceEnd;
  bool _loading = true;
  bool _busy = false;
  bool _targetReady = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadTargetBounds();
  }

  @override
  void dispose() {
    final source = _source;
    if (source != null) {
      unawaited(widget.service.discardSource(source).catchError((_) {}));
    }
    super.dispose();
  }

  Future<void> _loadTargetBounds() async {
    try {
      final bounds = await widget.service.readBounds(widget.target.path);
      if (!mounted) {
        return;
      }
      setState(() {
        _targetBounds = bounds;
        _targetStart = bounds.firstTransaction;
        _targetEnd = bounds.lastTransaction;
        _loading = false;
        _targetReady = true;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = '读取账本 A 失败：$error';
        _loading = false;
      });
    }
  }

  Future<void> _createBlankSource() async {
    final name = await _requestSourceName('空白账本 B');
    if (name == null) {
      return;
    }
    await _prepareSource(() => widget.service.createBlankSource(name: name));
  }

  Future<void> _importSqliteSource() async {
    await _importSource(
      extensions: const ['sqlite', 'sqlite3', 'db', 'db3'],
      defaultName: 'SQLite 账本 B',
      loader: (path, name) =>
          widget.service.importSqliteSource(sourcePath: path, name: name),
    );
  }

  Future<void> _importKbfSource() async {
    await _importSource(
      extensions: const ['kbf'],
      defaultName: 'KBF 账本 B',
      loader: (path, name) =>
          widget.service.importKbfSource(sourcePath: path, name: name),
    );
  }

  Future<void> _importSource({
    required List<String> extensions,
    required String defaultName,
    required Future<LedgerMergeSource> Function(String path, String name)
    loader,
  }) async {
    final name = await _requestSourceName(defaultName);
    if (name == null || !mounted) {
      return;
    }
    while (mounted) {
      final FilePickerResult? result;
      try {
        result = await FilePicker.platform.pickFiles(
          type: Platform.isIOS ? FileType.any : FileType.custom,
          allowedExtensions: Platform.isIOS ? null : extensions,
          withData: false,
        );
      } catch (error) {
        debugPrint('Unable to select a merge source: $error');
        if (mounted) {
          setState(() => _errorMessage = '无法打开文件选择器，请重试。');
        }
        return;
      }

      final file = result?.files.single;
      final path = file?.path;
      if (file == null || path == null || !mounted) {
        return;
      }
      if (_hasExtension(file.name, extensions)) {
        await _prepareSource(() => loader(path, name));
        return;
      }

      final retry = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('文件类型不匹配'),
          content: Text(
            '请选择 ${extensions.map((value) => '.$value').join('、')} 文件。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('重新选择文件'),
            ),
          ],
        ),
      );
      if (retry != true) {
        return;
      }
    }
  }

  Future<void> _prepareSource(
    Future<LedgerMergeSource> Function() loader,
  ) async {
    if (_busy || !_targetReady) {
      return;
    }
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    LedgerMergeSource? prepared;
    try {
      prepared = await loader();
      final bounds = await widget.service.readBounds(prepared.databasePath);
      if (!mounted) {
        await widget.service.discardSource(prepared);
        return;
      }
      final previous = _source;
      setState(() {
        _source = prepared;
        _sourceBounds = bounds;
        _sourceStart = bounds.firstTransaction;
        _sourceEnd = bounds.lastTransaction;
        _busy = false;
      });
      if (previous != null) {
        await widget.service.discardSource(previous);
      }
    } catch (error) {
      if (prepared != null) {
        await widget.service.discardSource(prepared);
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = switch (error) {
          SqliteException() || FormatException() =>
            '无法读取账本 B，请确认文件是有效的 SQLite 账本或 KBF 备份。',
          _ => '无法准备账本 B，请检查文件后重试。',
        };
        _busy = false;
      });
    }
  }

  Future<void> _chooseAnotherSource() async {
    if (_busy) {
      return;
    }
    final source = _source;
    setState(() {
      _source = null;
      _sourceBounds = const LedgerMergeBounds.empty();
      _sourceStart = null;
      _sourceEnd = null;
      _errorMessage = null;
    });
    if (source != null) {
      await widget.service.discardSource(source);
    }
  }

  Future<void> _confirmMerge() async {
    final source = _source;
    if (source == null || _busy || !_rangesAreValid) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('确认合并到“${widget.target.name}”？'),
        content: const Text('合并后，被排除日期中的账目将无法查看，且无法撤销。请确认已备份需要保留的数据。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('merge-final-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认合并'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }

    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      final result = await widget.service.merge(
        target: widget.target,
        source: source,
        targetStart: _targetStart,
        targetEnd: _targetEnd,
        sourceStart: _sourceStart,
        sourceEnd: _sourceEnd,
      );
      _source = null;
      try {
        await widget.service.discardSource(source);
      } catch (_) {
        // The merge is already durable; a temporary-file cleanup error must
        // not be presented as a failed merge.
      }
      if (mounted) {
        Navigator.of(context).pop(result);
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = '合并失败：$error';
        _busy = false;
      });
    }
  }

  bool get _rangesAreValid {
    return _rangeIsValid(_targetStart, _targetEnd) &&
        _rangeIsValid(_sourceStart, _sourceEnd);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: Text('合并到 ${widget.target.name}')),
        body: SafeArea(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                  children: [
                    if (_busy) ...[
                      const LinearProgressIndicator(),
                      const SizedBox(height: 12),
                    ],
                    if (_errorMessage != null) ...[
                      Text(
                        _errorMessage!,
                        key: const ValueKey('merge-error'),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (!_targetReady)
                      const SizedBox.shrink()
                    else if (_source == null)
                      _SourceSelection(
                        busy: _busy,
                        onCreateBlank: _createBlankSource,
                        onImportSqlite: _importSqliteSource,
                        onImportKbf: _importKbfSource,
                      )
                    else
                      _buildReview(),
                  ],
                ),
        ),
        bottomNavigationBar: _source == null || !_targetReady
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: FilledButton.icon(
                    key: const ValueKey('merge-confirm-button'),
                    onPressed: _busy || !_rangesAreValid ? null : _confirmMerge,
                    icon: const Icon(Icons.merge),
                    label: Text('合并到${widget.target.name}'),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildReview() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          color: Theme.of(context).colorScheme.secondaryContainer,
          child: const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'A、B 各自保留所选日期范围内的流水，结果取并集；账户、收入/支出分类和外币也取并集。默认保留双方全部流水。',
            ),
          ),
        ),
        const SizedBox(height: 12),
        _LedgerRangeCard(
          key: const ValueKey('merge-target-card'),
          label: '账本 A（现有账本）',
          name: widget.target.name,
          bounds: _targetBounds,
          start: _targetStart,
          end: _targetEnd,
          dateFormat: _dateFormat,
          enabled: !_busy,
          onStartChanged: (value) => setState(() => _targetStart = value),
          onEndChanged: (value) => setState(() => _targetEnd = value),
          onReset: () => setState(() {
            _targetStart = _targetBounds.firstTransaction;
            _targetEnd = _targetBounds.lastTransaction;
          }),
        ),
        const SizedBox(height: 12),
        _LedgerRangeCard(
          key: const ValueKey('merge-source-card'),
          label: '账本 B（待合并）',
          name: _source!.name,
          bounds: _sourceBounds,
          start: _sourceStart,
          end: _sourceEnd,
          dateFormat: _dateFormat,
          enabled: !_busy,
          onStartChanged: (value) => setState(() => _sourceStart = value),
          onEndChanged: (value) => setState(() => _sourceEnd = value),
          onReset: () => setState(() {
            _sourceStart = _sourceBounds.firstTransaction;
            _sourceEnd = _sourceBounds.lastTransaction;
          }),
        ),
        const SizedBox(height: 8),
        const Text('日期按自然日计算，开始和结束日期都包含在内。', textAlign: TextAlign.center),
        TextButton.icon(
          onPressed: _busy ? null : _chooseAnotherSource,
          icon: const Icon(Icons.refresh),
          label: const Text('重新选择账本 B'),
        ),
      ],
    );
  }

  Future<String?> _requestSourceName(String initialName) {
    return showDialog<String>(
      context: context,
      builder: (context) => _MergeSourceNameDialog(initialName: initialName),
    );
  }
}

class _SourceSelection extends StatelessWidget {
  const _SourceSelection({
    required this.busy,
    required this.onCreateBlank,
    required this.onImportSqlite,
    required this.onImportKbf,
  });

  final bool busy;
  final VoidCallback onCreateBlank;
  final VoidCallback onImportSqlite;
  final VoidCallback onImportKbf;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('选择要并入的账本 B', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text('账本 B 仅在本次合并中使用，不会新增到首页账本列表。'),
        const SizedBox(height: 20),
        FilledButton.icon(
          key: const ValueKey('merge-blank-source'),
          onPressed: busy ? null : onCreateBlank,
          icon: const Icon(Icons.note_add_outlined),
          label: const Text('创建空白账本'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const ValueKey('merge-sqlite-source'),
          onPressed: busy ? null : onImportSqlite,
          icon: const Icon(Icons.storage),
          label: const Text('从 SQLite 创建'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const ValueKey('merge-kbf-source'),
          onPressed: busy ? null : onImportKbf,
          icon: const Icon(Icons.archive_outlined),
          label: const Text('从随手记本地备份导出的 KBF 文件创建'),
        ),
      ],
    );
  }
}

class _LedgerRangeCard extends StatelessWidget {
  const _LedgerRangeCard({
    super.key,
    required this.label,
    required this.name,
    required this.bounds,
    required this.start,
    required this.end,
    required this.dateFormat,
    required this.enabled,
    required this.onStartChanged,
    required this.onEndChanged,
    required this.onReset,
  });

  final String label;
  final String name;
  final LedgerMergeBounds bounds;
  final DateTime? start;
  final DateTime? end;
  final DateFormat dateFormat;
  final bool enabled;
  final ValueChanged<DateTime> onStartChanged;
  final ValueChanged<DateTime> onEndChanged;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final hasTransactions = !bounds.isEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 4),
            Text(name, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Text(
              hasTransactions
                  ? '首笔：${_format(bounds.firstTransaction)}    末笔：${_format(bounds.lastTransaction)}'
                  : '首笔：暂无账目    末笔：暂无账目',
            ),
            const SizedBox(height: 12),
            if (hasTransactions) ...[
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: ValueKey('merge-start-$label'),
                    onPressed: enabled ? () => _pickDate(context, true) : null,
                    icon: const Icon(Icons.calendar_today_outlined),
                    label: Text('开始 ${start == null ? '未选择' : _format(start)}'),
                  ),
                  OutlinedButton.icon(
                    key: ValueKey('merge-end-$label'),
                    onPressed: enabled ? () => _pickDate(context, false) : null,
                    icon: const Icon(Icons.event_outlined),
                    label: Text('结束 ${end == null ? '未选择' : _format(end)}'),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: enabled ? onReset : null,
                  child: const Text('恢复全部日期'),
                ),
              ),
            ] else
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('该账本没有流水，无需选择日期范围。'),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickDate(BuildContext context, bool isStart) async {
    final first = isStart
        ? bounds.firstTransaction!
        : start ?? bounds.firstTransaction!;
    final last = isStart
        ? end ?? bounds.lastTransaction!
        : bounds.lastTransaction!;
    final current = isStart
        ? start ?? bounds.firstTransaction!
        : end ?? bounds.lastTransaction!;
    final selected = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: first,
      lastDate: last,
      helpText: isStart ? '选择开始日期' : '选择结束日期',
    );
    if (selected == null) {
      return;
    }
    if (isStart) {
      onStartChanged(selected);
    } else {
      onEndChanged(selected);
    }
  }

  String _format(DateTime? value) {
    return value == null ? '暂无账目' : dateFormat.format(value);
  }
}

class _MergeSourceNameDialog extends StatefulWidget {
  const _MergeSourceNameDialog({required this.initialName});

  final String initialName;

  @override
  State<_MergeSourceNameDialog> createState() => _MergeSourceNameDialogState();
}

class _MergeSourceNameDialogState extends State<_MergeSourceNameDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final name = _controller.text.trim();
      validateLedgerName(name);
      Navigator.of(context).pop(name);
    } on ArgumentError catch (error) {
      setState(() {
        _errorText = error.message?.toString() ?? error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('命名账本 B'),
      content: TextField(
        key: const ValueKey('merge-source-name'),
        controller: _controller,
        autofocus: true,
        maxLength: LedgerRepository.maxLedgerNameLength,
        decoration: InputDecoration(labelText: '账本名称', errorText: _errorText),
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('继续')),
      ],
    );
  }
}

bool _rangeIsValid(DateTime? start, DateTime? end) {
  if (start == null || end == null) {
    return start == null && end == null;
  }
  return !DateUtils.dateOnly(start).isAfter(DateUtils.dateOnly(end));
}

bool _hasExtension(String path, List<String> extensions) {
  final lower = path.toLowerCase();
  return extensions.any((extension) => lower.endsWith('.$extension'));
}
