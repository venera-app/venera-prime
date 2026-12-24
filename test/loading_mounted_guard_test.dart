import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/res.dart';

class _TestLoadingWidget extends StatefulWidget {
  const _TestLoadingWidget({
    required this.loader,
    required this.onLoaded,
    this.onStateCreated,
  });

  final Future<Res<int>> Function() loader;
  final Future<void> Function() onLoaded;
  final void Function(_TestLoadingWidgetState state)? onStateCreated;

  @override
  State<_TestLoadingWidget> createState() => _TestLoadingWidgetState();
}

class _TestLoadingWidgetState extends LoadingState<_TestLoadingWidget, int> {
  @override
  void initState() {
    widget.onStateCreated?.call(this);
    super.initState();
  }

  @override
  Widget buildContent(BuildContext context, int data) => Text('$data');

  @override
  Widget buildError() => Text(error ?? 'error');

  @override
  Future<Res<int>> loadData() => widget.loader();

  @override
  Future<Res<int>> loadDataWithRetry() => widget.loader();

  @override
  Future<void> onDataLoaded() => widget.onLoaded();
}

void main() {
  testWidgets(
    'LoadingState.initState skips setState if disposed during onDataLoaded',
    (tester) async {
      final onLoadedCompleter = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: _TestLoadingWidget(
            loader: () async => const Res(42),
            onLoaded: () => onLoadedCompleter.future,
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      onLoadedCompleter.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'LoadingState.retry skips setState if disposed during load or onDataLoaded',
    (tester) async {
      var loadCompleter = Completer<Res<int>>();
      var onLoadedCompleter = Completer<void>();
      _TestLoadingWidgetState? state;

      await tester.pumpWidget(
        MaterialApp(
          home: _TestLoadingWidget(
            loader: () => loadCompleter.future,
            onLoaded: () => onLoadedCompleter.future,
            onStateCreated: (s) => state = s,
          ),
        ),
      );
      loadCompleter.complete(const Res.error('boom'));
      await tester.pump();
      await tester.pump();

      loadCompleter = Completer<Res<int>>();
      onLoadedCompleter = Completer<void>();
      state!.retry();
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      loadCompleter.complete(const Res.error('late failure'));
      await tester.pump();
      expect(tester.takeException(), isNull);

      loadCompleter = Completer<Res<int>>();
      onLoadedCompleter = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: _TestLoadingWidget(
            loader: () => loadCompleter.future,
            onLoaded: () => onLoadedCompleter.future,
            onStateCreated: (s) => state = s,
          ),
        ),
      );
      loadCompleter.complete(const Res.error('boom2'));
      await tester.pump();
      await tester.pump();

      loadCompleter = Completer<Res<int>>();
      state!.retry();
      loadCompleter.complete(const Res(7));
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      onLoadedCompleter.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
