part of 'comic_source_page.dart';

String _sourceCheckStageLabel(SourceCheckStage stage) => stage.label;

class _SourceCheckTile extends StatelessWidget {
  const _SourceCheckTile({required this.source});
  final ComicSource source;

  @override
  Widget build(BuildContext context) {
    final manager = SourceCheckManager.instance;
    return AnimatedBuilder(
      animation: manager,
      builder: (context, _) {
        final result = manager.resultFor(source);
        final checking = manager.isChecking(source.key);
        return ListTile(
          title: Text('Check readability'.tl),
          subtitle: Text(
            checking
                ? 'Checking readability…'.tl
                : result == null
                ? 'Not checked'.tl
                : result.readable
                ? 'Readable'.tl
                : 'Check failed at @stage'.tlParams({
                    'stage': _sourceCheckStageLabel(result.stage),
                  }),
          ),
          leading: checking
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  result == null
                      ? Icons.help_outline
                      : result.readable
                      ? Icons.check_circle_outline
                      : Icons.error_outline,
                ),
          trailing: TextButton(
            onPressed: () => showDialog(
              context: context,
              builder: (_) => _SourceCheckDialog(source: source),
            ),
            child: Text('Check'.tl),
          ),
        );
      },
    );
  }
}

class _SourceCheckDialog extends StatefulWidget {
  const _SourceCheckDialog({required this.source});
  final ComicSource source;

  @override
  State<_SourceCheckDialog> createState() => _SourceCheckDialogState();
}

class _SourceCheckDialogState extends State<_SourceCheckDialog> {
  final _id = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (SourceCheckManager.instance.resultFor(widget.source) == null) {
      unawaited(SourceCheckManager.instance.check(widget.source));
    }
  }

  @override
  void dispose() {
    _id.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final manager = SourceCheckManager.instance;
    return AnimatedBuilder(
      animation: manager,
      builder: (context, _) {
        final result = manager.resultFor(source);
        final checking = manager.isChecking(source.key);
        return AlertDialog(
          title: Text('${'Check readability'.tl} · ${source.name}'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Checks a sample comic, its chapter and an image using your current source settings.'
                        .tl,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _id,
                    enabled: !checking,
                    decoration: InputDecoration(
                      labelText: 'Comic ID (optional)'.tl,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (checking) ...[
                    const LinearProgressIndicator(),
                    Text('Checking readability…'.tl),
                    if (manager.stageFor(source.key) case final stage?)
                      Text(_sourceCheckStageLabel(stage)),
                  ] else if (result != null) ...[
                    Text(
                      result.readable
                          ? 'Readable'.tl
                          : 'Check failed at @stage'.tlParams({
                              'stage': _sourceCheckStageLabel(result.stage),
                            }),
                    ),
                    if (result.comic != null) Text(result.comic!.title),
                    if (result.error != null) SelectableText(result.error!),
                    if (result.readable)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Image(
                          height: 200,
                          image: ReaderImageProvider(
                            result.imageKey!,
                            source.key,
                            result.comic!.id,
                            result.episode ?? '0',
                            1,
                          ),
                          errorBuilder: (_, error, _) => Text(error.toString()),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(checking ? 'Continue in background'.tl : 'Close'.tl),
            ),
            FilledButton(
              onPressed: checking
                  ? null
                  : () {
                      unawaited(manager.check(source, comicId: _id.text));
                    },
              child: Text('Check again'.tl),
            ),
          ],
        );
      },
    );
  }
}

class _BatchCheckDialog extends StatefulWidget {
  const _BatchCheckDialog();
  @override
  State<_BatchCheckDialog> createState() => _BatchCheckDialogState();
}

class _BatchCheckDialogState extends State<_BatchCheckDialog> {
  final sources = ComicSource.all().toList();
  late final selected = sources.toSet();
  final manager = SourceCheckManager.instance;
  bool running = false;
  bool stop = false;
  int completed = 0;

  Future<void> run() async {
    setState(() {
      running = true;
      stop = false;
      completed = 0;
    });
    try {
      for (final source in sources.where(selected.contains)) {
        if (!mounted || stop) break;
        if (identical(ComicSource.find(source.key), source)) {
          await manager.check(source);
        }
        if (mounted) setState(() => completed++);
      }
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('${'Check all sources'.tl} ($completed/${selected.length})'),
    content: SizedBox(
      width: 440,
      height: 400,
      child: Column(
        children: [
          Text(
            'Check a sample chapter and image for each selected source. This may use reading quotas.'
                .tl,
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: manager,
              builder: (context, _) => ListView.builder(
                itemCount: sources.length,
                itemBuilder: (context, index) {
                  final source = sources[index];
                  final result = manager.resultFor(source);
                  final stage = manager.stageFor(source.key);
                  return CheckboxListTile(
                    title: Text(source.name),
                    value: selected.contains(source),
                    subtitle: Text(
                      stage?.label ??
                          (result == null
                              ? 'Not checked'.tl
                              : result.readable
                              ? 'Readable'.tl
                              : 'Check failed at @stage'.tlParams({
                                  'stage': result.stage.label,
                                })),
                    ),
                    onChanged: running
                        ? null
                        : (value) => setState(() {
                            completed = 0;
                            if (value == true) {
                              selected.add(source);
                            } else {
                              selected.remove(source);
                            }
                          }),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text('Close'.tl),
      ),
      if (running)
        TextButton(
          onPressed: stop ? null : () => setState(() => stop = true),
          child: Text('Stop after current source'.tl),
        )
      else
        FilledButton(
          onPressed: selected.isEmpty ? null : run,
          child: Text('Check'.tl),
        ),
    ],
  );
}
