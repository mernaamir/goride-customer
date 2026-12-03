import 'dart:async';

/// Debounced, latest-request-wins runner for search-as-you-type.
///
/// A query runs only after [debounce] without further changes, queries shorter
/// than [minLength] clear the results without a request, and a result is
/// delivered only if no newer query (or [cancel]) happened while it was in
/// flight — a slow response can never overwrite a newer one.
class DebouncedLatestSearch<T> {
  DebouncedLatestSearch({
    required this.search,
    required this.onResult,
    required this.onCleared,
    this.onStarted,
    this.debounce = const Duration(milliseconds: 350),
    this.minLength = 2,
  });

  final Future<T> Function(String query) search;
  final void Function(String query, T result) onResult;
  final void Function() onCleared;
  final void Function()? onStarted;
  final Duration debounce;
  final int minLength;

  Timer? _timer;
  int _generation = 0;
  bool _disposed = false;

  void queryChanged(String text) {
    if (_disposed) return;
    _timer?.cancel();
    final int generation = ++_generation;
    final String query = text.trim();
    _timer = Timer(debounce, () {
      if (_disposed || generation != _generation) return;
      if (query.length < minLength) {
        onCleared();
        return;
      }
      _run(query, generation);
    });
  }

  Future<void> _run(String query, int generation) async {
    onStarted?.call();
    T result;
    try {
      result = await search(query);
    } catch (_) {
      if (!_disposed && generation == _generation) onCleared();
      return;
    }
    if (_disposed || generation != _generation) return;
    onResult(query, result);
  }

  /// Drops the pending query and ignores any in-flight result.
  void cancel() {
    _timer?.cancel();
    _generation++;
  }

  void dispose() {
    _disposed = true;
    cancel();
  }
}
