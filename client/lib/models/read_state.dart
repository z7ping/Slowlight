/// Read-side state only. Write acknowledgement and retry semantics remain
/// owned by the domain. A successful empty collection is a confirmed value.
enum ReadPhase { unread, initialLoading, ready, partial, refreshing, failed, stale }

ReadPhase readPhase({
  required bool confirmed,
  required bool loading,
  required bool failed,
  bool partial = false,
}) {
  if (loading) return confirmed ? ReadPhase.refreshing : ReadPhase.initialLoading;
  if (failed) return confirmed ? ReadPhase.stale : ReadPhase.failed;
  if (!confirmed) return ReadPhase.unread;
  return partial ? ReadPhase.partial : ReadPhase.ready;
}

/// One scoped read slot. Every begin supersedes earlier requests. Switching
/// identity discards previous values, including confirmed empty collections.
/// Callers continue to guard widget lifetime and account/repository identity.
class ReadState<T extends Object> {
  Object? _identity;
  int _revision = 0;
  T? _value;
  bool _loading = false;
  Object? _error;
  bool _partial = false;

  T? get value => _value;
  bool get confirmed => _value != null;
  bool get loading => _loading;
  Object? get error => _error;
  ReadPhase get phase => readPhase(
    confirmed: confirmed, loading: loading, failed: error != null,
    partial: _partial,
  );

  int begin(Object identity) {
    if (_identity != identity) {
      _value = null;
      _partial = false;
      _identity = identity;
    }
    _error = null;
    _loading = true;
    return ++_revision;
  }

  bool accepts(int revision) => revision == _revision && _loading;

  bool complete(int revision, T value, {bool partial = false}) {
    if (!accepts(revision)) return false;
    _value = value;
    _partial = partial;
    _loading = false;
    return true;
  }

  bool fail(int revision, Object error) {
    if (!accepts(revision)) return false;
    _error = error;
    _loading = false;
    return true;
  }

  void reset() {
    ++_revision;
    _identity = null;
    _value = null;
    _loading = false;
    _error = null;
    _partial = false;
  }
}
