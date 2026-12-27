import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../providers/auth_provider.dart';
import '../providers/library_provider.dart';
import '../services/librarian_service.dart';
import '../services/tailscale_service.dart';
import '../utils/haptics.dart';
import '../widgets/book_detail_sheet.dart' show showBookDetailSheet;
import '../widgets/expressive.dart';
import '../widgets/librarian_widgets.dart';
import '../widgets/overlay_toast.dart';
import '../widgets/tailscale_toggle_pill.dart';

/// Full Librarian interface: Find, Requests, Following, and Notifications (ntfy).
class LibrarianScreen extends StatefulWidget {
  final int initialTab;
  final String initialQuery;

  const LibrarianScreen({
    super.key,
    this.initialTab = 0,
    this.initialQuery = '',
  });

  static Future<void> open(
    BuildContext context, {
    int initialTab = 0,
    String initialQuery = '',
  }) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LibrarianScreen(
          initialTab: initialTab,
          initialQuery: initialQuery,
        ),
      ),
    );
  }

  @override
  State<LibrarianScreen> createState() => _LibrarianScreenState();
}

class _LibrarianScreenState extends State<LibrarianScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final TabController _tabs;
  final _librarian = LibrarianService();
  final _tailscale = TailscaleService();
  Timer? _pollTimer;
  bool _reconnecting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabs = TabController(
      length: 4,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 3),
    );
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
    _librarian.bindAuth(context.read<AuthProvider>());
    _bootstrap();
    _pollTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!mounted) return;
      if (_librarian.signedIn && _librarian.activeCount > 0 && (_tabs.index == 0 || _tabs.index == 1)) {
        unawaited(_librarian.refreshOpen().catchError((_) => <Map<String, dynamic>>[]));
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_tailscale.refresh());
    }
  }

  Future<void> _bootstrap() async {
    unawaited(_tailscale.refresh());
    if (!_librarian.signedIn) return;
    unawaited(_librarian.loadHealth().catchError((_) => <String, dynamic>{}));
    unawaited(_librarian.loadMe().catchError((_) => <String, dynamic>{}));
    if (_librarian.openRequests == null) {
      unawaited(_librarian.refreshOpen().catchError((_) => <Map<String, dynamic>>[]));
    }
  }

  Future<void> _retryConnection({bool turnOnTailscale = false}) async {
    if (_reconnecting) return;
    setState(() => _reconnecting = true);
    try {
      await _librarian.reconnect(turnOnTailscale: turnOnTailscale);
      if (mounted) {
        unawaited(context.read<LibraryProvider>().tryReconnect());
      }
      await Future.wait([
        _librarian.loadMe().catchError((_) => <String, dynamic>{}),
        _librarian.refreshOpen().catchError((_) => <Map<String, dynamic>>[]),
        _librarian.loadDone().catchError((_) => <Map<String, dynamic>>[]),
        _librarian.loadFollows().catchError((_) => <Map<String, dynamic>>[]),
      ]);
    } on LibrarianException catch (e) {
      if (mounted) {
        showOverlayToast(context, e.message, icon: Icons.cloud_off_rounded);
      }
    } finally {
      if (mounted) setState(() => _reconnecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([_librarian, _tailscale]),
      builder: (context, _) {
        final openCount = _librarian.openCount;
        final offline = !_librarian.online || !_librarian.signedIn;
        final paused = _librarian.isPaused;
        final canTurnOnTs = _tailscale.installed && !_tailscale.connected;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Librarian', style: TextStyle(fontWeight: FontWeight.w700)),
            actions: const [
              Padding(
                padding: EdgeInsets.only(right: 12),
                child: TailscaleTogglePill(),
              ),
            ],
            bottom: TabBar(
              controller: _tabs,
              isScrollable: false,
              labelStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              unselectedLabelStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
              tabs: [
                const Tab(text: 'Find'),
                Tab(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Flexible(child: Text('Requests', overflow: TextOverflow.ellipsis)),
                      if (openCount > 0) ...[
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '$openCount',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: cs.primary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const Tab(text: 'Following'),
                const Tab(text: 'Alerts'),
              ],
            ),
          ),
          body: Column(
            children: [
              if (offline)
                Container(
                  margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: cs.errorContainer.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: cs.error.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.cloud_off_rounded, size: 20, color: cs.error),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          canTurnOnTs
                              ? 'Server unreachable — Tailscale is off.'
                              : 'Can\'t reach your Librarian server right now.',
                          style: TextStyle(fontSize: 13, color: cs.onSurface),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (_reconnecting || _tailscale.busy)
                        const SizedBox(
                          width: 18,
                          height: 18,
                          child: AdaptiveSpinner(strokeWidth: 2),
                        )
                      else if (canTurnOnTs)
                        FilledButton.tonal(
                          onPressed: () => _retryConnection(turnOnTailscale: true),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('Turn on Tailscale', style: TextStyle(fontSize: 12)),
                        )
                      else
                        TextButton(
                          onPressed: () => _retryConnection(),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('Retry', style: TextStyle(fontSize: 12)),
                        ),
                    ],
                  ),
                )
              else if (paused)
                Container(
                  margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.amber.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.pause_circle_outline_rounded, size: 20, color: Colors.amber),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Finding books is paused on your server right now. Listening is unaffected.',
                          style: TextStyle(fontSize: 12.5, color: cs.onSurface),
                        ),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: TabBarView(
                  controller: _tabs,
                  children: [
                    _FindTab(
                      initialQuery: widget.initialQuery,
                      onSwitchToRequests: () => _tabs.animateTo(1),
                    ),
                    _RequestsTab(
                      onSwitchToFind: () => _tabs.animateTo(0),
                    ),
                    const _FollowingTab(),
                    const _NotificationsTab(),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/* ─────────────────────────── FIND TAB ─────────────────────────── */

class _FindTab extends StatefulWidget {
  final String initialQuery;
  final VoidCallback onSwitchToRequests;

  const _FindTab({
    required this.initialQuery,
    required this.onSwitchToRequests,
  });

  @override
  State<_FindTab> createState() => _FindTabState();
}

class _FindTabState extends State<_FindTab> with AutomaticKeepAliveClientMixin {
  static const _recentKey = 'abs_librarian_recent_searches';
  static const _maxRecent = 8;

  final _librarian = LibrarianService();
  late final TextEditingController _controller;
  final _focusNode = FocusNode();
  Timer? _debounce;
  int _seq = 0;
  bool _searching = false;
  String? _error;
  String _filter = 'all';
  List<String> _recent = [];
  final Set<String> _gettingKeys = {};

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final startText = widget.initialQuery.isNotEmpty
        ? widget.initialQuery
        : _librarian.lastSearchQuery;
    _controller = TextEditingController(text: startText);
    _loadRecent();
    if (widget.initialQuery.trim().length >= 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runSearch(widget.initialQuery.trim(), force: true);
      });
    } else if (_librarian.lastSearchResults == null && startText.trim().length >= 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runSearch(startText.trim());
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _loadRecent() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_recentKey) ?? const [];
    if (mounted) setState(() => _recent = List<String>.from(list));
  }

  Future<void> _saveRecent(String q) async {
    final clean = q.trim();
    if (clean.length < 2) return;
    final next = [
      clean,
      ..._recent.where((x) => x.toLowerCase() != clean.toLowerCase()),
    ].take(_maxRecent).toList();
    setState(() => _recent = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_recentKey, next);
  }

  Future<void> _clearRecent() async {
    setState(() => _recent = []);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_recentKey);
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    setState(() => _error = null);
    final text = value.trim();
    if (text.isEmpty) {
      _seq++;
      setState(() {
        _searching = false;
        _filter = 'all';
      });
      _librarian.clearSearch();
      return;
    }
    if (text.length < 2) return;
    _debounce = Timer(const Duration(milliseconds: 450), () => _runSearch(text));
  }

  Future<void> _runSearch(String text, {bool force = false}) async {
    if (!force && text == _librarian.lastSearchQuery && _librarian.lastSearchResults != null) {
      return;
    }
    final seq = ++_seq;
    setState(() {
      _searching = true;
      _error = null;
      _filter = 'all';
    });
    try {
      await _librarian.search(text);
      if (!mounted || seq != _seq) return;
      unawaited(_saveRecent(text));
    } on LibrarianException catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() => _error = e.offline ? null : e.message);
    } finally {
      if (mounted && seq == _seq) setState(() => _searching = false);
    }
  }

  String _liveState(Map<String, dynamic> r) {
    final live = _librarian.findRequestById(r['request_id']?.toString());
    return (live?['state'] ?? r['state'] ?? 'available').toString();
  }

  Future<void> _getBook(Map<String, dynamic> r) async {
    final key = (r['key'] ?? r['title'] ?? '').toString();
    if (_gettingKeys.contains(key)) return;
    Haptics.light();
    setState(() => _gettingKeys.add(key));
    try {
      final res = await _librarian.request(r);
      if (!mounted) return;
      final st = (res['state'] ?? '').toString();
      if (st == 'owned') {
        _librarian.patchSearchResult(key, {
          'state': 'owned',
          'library_item_id': res['library_item_id'],
        });
        showOverlayToast(context, '${r['title']} is already in your library', icon: Icons.check_circle_outline_rounded);
      } else if (res['id'] != null) {
        _librarian.patchSearchResult(key, {
          'state': st,
          'request_id': res['id'],
          'library_item_id': res['library_item_id'],
        });
        showOverlayToast(
          context,
          'Requested ${r['title']}. Your server is looking for it now.',
          icon: Icons.download_rounded,
        );
      }
    } on LibrarianException catch (e) {
      if (mounted) {
        showOverlayToast(
          context,
          e.offline ? 'Couldn\'t reach your server, so nothing was requested.' : e.message,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _gettingKeys.remove(key));
    }
  }

  void _openInspectSheet(Map<String, dynamic> r) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final tt = Theme.of(ctx).textTheme;
        return ListenableBuilder(
          listenable: _librarian,
          builder: (ctx, _) {
            final key = (r['key'] ?? r['title'] ?? '').toString();
            final live = _librarian.findRequestById(r['request_id']?.toString());
            final state = (live?['state'] ?? r['state'] ?? 'available').toString();
            final itemId = (live?['library_item_id'] ?? r['library_item_id'])?.toString();
            final canGet = kLibrarianGettable.contains(state);
            final busy = _gettingKeys.contains(key);
            final title = (r['title'] ?? 'Untitled').toString();
            final subtitle = (r['subtitle'] ?? '').toString();
            final author = (r['author'] ?? '').toString();
            final series = (r['series'] ?? '').toString();
            final seriesNum = r['series_num'];
            final year = (r['year'] ?? '').toString();
            final narrator = (r['narrator'] ?? '').toString();
            final description = (r['description'] ?? '').toString();

            return Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.of(ctx).viewPadding.bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 16),
                        decoration: BoxDecoration(
                          color: cs.onSurface.withValues(alpha: 0.24),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LibrarianCover(cover: r['cover'], title: title, width: 76, height: 108, radius: 12),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(title, style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                              if (subtitle.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(subtitle, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                                ),
                              if (author.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(author, style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                                ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  if (series.isNotEmpty)
                                    _miniPill(
                                      cs,
                                      seriesNum != null && seriesNum.toString().isNotEmpty
                                          ? '$series #$seriesNum'
                                          : series,
                                    ),
                                  if (year.isNotEmpty && year != '0') _miniPill(cs, year),
                                  if (narrator.isNotEmpty) _miniPill(cs, narrator),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (description.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: Text(
                          description,
                          maxLines: 5,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.45),
                        ),
                      ),
                    const SizedBox(height: 18),
                    if (canGet)
                      FilledButton.icon(
                        onPressed: busy
                            ? null
                            : () async {
                                await _getBook(r);
                                if (ctx.mounted) Navigator.pop(ctx);
                              },
                        icon: busy
                            ? const SizedBox(width: 16, height: 16, child: AdaptiveSpinner(strokeWidth: 2))
                            : const Icon(Icons.download_rounded),
                        label: Text(busy ? 'Requesting…' : 'Get this audiobook'),
                      )
                    else if ((state == 'ready' || state == 'owned') && itemId != null && itemId.isNotEmpty)
                      FilledButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          showBookDetailSheet(context, itemId);
                        },
                        icon: const Icon(Icons.headphones_rounded),
                        label: Text(state == 'ready' ? 'Listen now' : 'Open in library'),
                      )
                    else
                      FilledButton.tonalIcon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          widget.onSwitchToRequests();
                        },
                        icon: const Icon(Icons.downloading_rounded),
                        label: Text('View request status (${kLibrarianStateText[state] ?? state})'),
                      ),
                    if (author.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () {
                          final first = author.split(',').first.trim();
                          Navigator.pop(ctx);
                          _controller.text = first;
                          _runSearch(first, force: true);
                        },
                        child: Text('More by ${author.split(',').first.trim()}'),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _miniPill(ColorScheme cs, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: cs.onSurface.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return ListenableBuilder(
      listenable: _librarian,
      builder: (context, _) {
        final results = _librarian.lastSearchResults;
        final showResults = results != null && _controller.text.trim().length >= 2;

        final allList = results ?? const <Map<String, dynamic>>[];
        final availCount = allList.where((r) => kLibrarianGettable.contains(_liveState(r))).length;
        final ownedCount = allList.where((r) {
          final st = _liveState(r);
          return st == 'owned' || st == 'ready';
        }).length;
        final reqCount = allList.length - availCount - ownedCount;

        final filtered = switch (_filter) {
          'available' => allList.where((r) => kLibrarianGettable.contains(_liveState(r))).toList(),
          'owned' => allList.where((r) {
              final st = _liveState(r);
              return st == 'owned' || st == 'ready';
            }).toList(),
          'requested' => allList.where((r) {
              final st = _liveState(r);
              return !kLibrarianGettable.contains(st) && st != 'owned' && st != 'ready';
            }).toList(),
          _ => allList,
        };

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: TextField(
                controller: _controller,
                focusNode: _focusNode,
                textInputAction: TextInputAction.search,
                onChanged: _onQueryChanged,
                onSubmitted: (v) {
                  _debounce?.cancel();
                  final q = v.trim();
                  if (q.length >= 2) _runSearch(q, force: true);
                },
                decoration: InputDecoration(
                  hintText: 'Title, author or series',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _searching
                      ? const Padding(
                          padding: EdgeInsets.all(14),
                          child: SizedBox(width: 18, height: 18, child: AdaptiveSpinner(strokeWidth: 2)),
                        )
                      : _controller.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () {
                                _controller.clear();
                                _onQueryChanged('');
                                _focusNode.requestFocus();
                              },
                            )
                          : null,
                  filled: true,
                  fillColor: cs.surfaceContainerHigh,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: Card(
                  color: cs.errorContainer.withValues(alpha: 0.4),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(child: Text(_error!, style: TextStyle(color: cs.error, fontSize: 13))),
                        TextButton(
                          onPressed: () => _runSearch(_controller.text.trim(), force: true),
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (showResults && allList.length > 1)
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    _chip('all', 'All', allList.length),
                    if (availCount > 0) _chip('available', 'Available', availCount),
                    if (ownedCount > 0) _chip('owned', 'In library', ownedCount),
                    if (reqCount > 0) _chip('requested', 'Requested', reqCount),
                  ],
                ),
              ),
            Expanded(
              child: _searching && (!showResults || allList.isEmpty)
                  ? const Center(child: AdaptiveSpinner(strokeWidth: 2.5))
                  : showResults
                      ? filtered.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(32),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.search_off_rounded, size: 44, color: cs.onSurfaceVariant.withValues(alpha: 0.5)),
                                    const SizedBox(height: 12),
                                    Text(
                                      _filter == 'all'
                                          ? 'Nothing found for "${_librarian.lastSearchQuery}"'
                                          : 'No results match this filter.',
                                      textAlign: TextAlign.center,
                                      style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 6),
                                    if (_filter != 'all')
                                      TextButton(
                                        onPressed: () => setState(() => _filter = 'all'),
                                        child: Text('Show all ${allList.length}'),
                                      )
                                    else
                                      Text(
                                        'Try just the title, or the author\'s last name.',
                                        style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                                      ),
                                  ],
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.of(context).viewPadding.bottom),
                              itemCount: filtered.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 8),
                              itemBuilder: (context, i) => _buildResultCard(filtered[i]),
                            )
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                          children: [
                            if (_recent.isNotEmpty) ...[
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'RECENT SEARCHES',
                                    style: tt.labelSmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      letterSpacing: 0.8,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: _clearRecent,
                                    child: const Text('Clear', style: TextStyle(fontSize: 12)),
                                  ),
                                ],
                              ),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: _recent
                                    .map((q) => ActionChip(
                                          avatar: const Icon(Icons.history_rounded, size: 16),
                                          label: Text(q, overflow: TextOverflow.ellipsis),
                                          onPressed: () {
                                            _controller.text = q;
                                            _runSearch(q, force: true);
                                          },
                                        ))
                                    .toList(),
                              ),
                              const SizedBox(height: 20),
                            ],
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                                child: Column(
                                  children: [
                                    Container(
                                      width: 56,
                                      height: 56,
                                      decoration: BoxDecoration(
                                        color: cs.primary.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(16),
                                      ),
                                      child: Icon(Icons.travel_explore_rounded, size: 30, color: cs.primary),
                                    ),
                                    const SizedBox(height: 14),
                                    Text(
                                      'Find an audiobook',
                                      style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      'Search by title, author or series. Tap Get on any book you don\'t have and your server finds, downloads, and adds it to your library.',
                                      textAlign: TextAlign.center,
                                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.45),
                                    ),
                                    if (_librarian.openCount > 0) ...[
                                      const SizedBox(height: 16),
                                      FilledButton.icon(
                                        onPressed: widget.onSwitchToRequests,
                                        icon: const Icon(Icons.download_rounded, size: 18),
                                        label: Text(
                                          '${_librarian.openCount} request${_librarian.openCount == 1 ? '' : 's'} in progress',
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
            ),
          ],
        );
      },
    );
  }

  Widget _chip(String id, String label, int count) {
    final selected = _filter == id;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text('$label ($count)'),
        selected: selected,
        onSelected: (_) => setState(() => _filter = id),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _buildResultCard(Map<String, dynamic> r) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final key = (r['key'] ?? r['title'] ?? '').toString();
    final live = _librarian.findRequestById(r['request_id']?.toString());
    final state = (live?['state'] ?? r['state'] ?? 'available').toString();
    final itemId = (live?['library_item_id'] ?? r['library_item_id'])?.toString();
    final progress = librarianPercent(live != null ? live['progress'] : r['progress']);
    final canGet = kLibrarianGettable.contains(state);
    final greyed = state == 'cancelled' || state == 'missing';
    final spinning = kLibrarianActive.contains(state) && state != 'downloading';
    final busy = _gettingKeys.contains(key);
    final title = (r['title'] ?? 'Untitled').toString();
    final subtitle = (r['subtitle'] ?? '').toString();
    final line = librarianBookLine(r);

    String note = '';
    if (state == 'requested_by_someone') {
      note = 'Someone else asked for this. Get it too to hear when it\'s ready.';
    } else if (state == 'not_found') {
      note = 'Not found yet · server checks again every few hours';
    } else if (state == 'cancelled') {
      note = 'Cancelled';
    } else if (state == 'missing') {
      note = 'Missing';
    } else if (live?['last_error'] != null && !kLibrarianDone.contains(state)) {
      note = 'A download failed; server is trying another.';
    }

    return Opacity(
      opacity: greyed ? 0.6 : 1.0,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openInspectSheet(r),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                LibrarianCover(cover: r['cover'], title: title),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, fontSize: 11.5),
                        ),
                      if (line.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            line,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, fontSize: 11.5),
                          ),
                        ),
                      if (note.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            note,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: state == 'not_found' ? Colors.amber.shade400 : cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (state == 'downloading')
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: (progress / 100.0).clamp(0.03, 1.0),
                              minHeight: 4,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (canGet)
                  FilledButton.icon(
                    onPressed: busy ? null : () => _getBook(r),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: busy
                        ? const SizedBox(width: 14, height: 14, child: AdaptiveSpinner(strokeWidth: 2))
                        : const Icon(Icons.download_rounded, size: 16),
                    label: Text(busy ? 'Getting' : 'Get', style: const TextStyle(fontSize: 12.5)),
                  )
                else if (state == 'ready' && itemId != null && itemId.isNotEmpty)
                  FilledButton.icon(
                    onPressed: () => showBookDetailSheet(context, itemId),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.headphones_rounded, size: 16),
                    label: const Text('Listen', style: TextStyle(fontSize: 12.5)),
                  )
                else if (state == 'owned')
                  ActionChip(
                    avatar: const Icon(Icons.check_circle_rounded, size: 16, color: Colors.green),
                    label: const Text('Owned', style: TextStyle(fontSize: 12)),
                    onPressed: (itemId != null && itemId.isNotEmpty)
                        ? () => showBookDetailSheet(context, itemId)
                        : null,
                  )
                else
                  ActionChip(
                    avatar: spinning
                        ? const SizedBox(width: 13, height: 13, child: AdaptiveSpinner(strokeWidth: 1.8))
                        : null,
                    label: Text(
                      state == 'downloading' ? '$progress%' : (kLibrarianChipText[state] ?? 'Requested'),
                      style: const TextStyle(fontSize: 12),
                    ),
                    onPressed: widget.onSwitchToRequests,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/* ─────────────────────────── REQUESTS TAB ─────────────────────────── */

class _RequestsTab extends StatefulWidget {
  final VoidCallback onSwitchToFind;

  const _RequestsTab({required this.onSwitchToFind});

  @override
  State<_RequestsTab> createState() => _RequestsTabState();
}

class _RequestsTabState extends State<_RequestsTab> with AutomaticKeepAliveClientMixin {
  final _librarian = LibrarianService();
  String _who = 'mine';
  String _filter = 'all';
  bool _hideCancelled = false;
  bool _loading = false;
  ({List<Map<String, dynamic>> open, List<Map<String, dynamic>> done})? _everyone;
  final Set<String> _busyIds = {};

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!_librarian.signedIn) return;
    setState(() => _loading = true);
    if (_librarian.me == null) {
      unawaited(_librarian.loadMe().catchError((_) => <String, dynamic>{}));
    }
    if (_librarian.follows == null) {
      unawaited(_librarian.loadFollows().catchError((_) => <Map<String, dynamic>>[]));
    }
    try {
      if (_who == 'everyone') {
        final ev = await _librarian.loadEveryone();
        if (mounted) setState(() => _everyone = ev);
      } else {
        await Future.wait([
          _librarian.refreshOpen(),
          _librarian.loadDone(),
        ]);
      }
    } on LibrarianException catch (e) {
      if (mounted && !e.offline) {
        showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _retry(Map<String, dynamic> r) async {
    final id = r['id']?.toString();
    if (id == null) return;
    Haptics.light();
    setState(() => _busyIds.add(id));
    try {
      await _librarian.retry(id);
      if (mounted) {
        final title = (r['book'] is Map ? r['book']['title'] : null) ?? 'it';
        showOverlayToast(context, 'Looking for $title again', icon: Icons.refresh_rounded);
      }
      await _load();
    } on LibrarianException catch (e) {
      if (mounted) showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  Future<void> _cancel(Map<String, dynamic> r) async {
    final id = r['id']?.toString();
    if (id == null) return;
    final title = (r['book'] is Map ? r['book']['title'] : null)?.toString() ?? 'This audiobook';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel this request?'),
        content: Text('$title won\'t be downloaded.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Cancel request')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busyIds.add(id));
    try {
      await _librarian.cancel(id);
      if (mounted) {
        showOverlayToast(context, 'Cancelled $title', icon: Icons.block_rounded);
      }
      if (_who == 'everyone') await _load();
    } on LibrarianException catch (e) {
      if (mounted) showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return ListenableBuilder(
      listenable: _librarian,
      builder: (context, _) {
        final openList = _who == 'everyone' ? _everyone?.open : _librarian.openRequests;
        final doneList = _who == 'everyone' ? _everyone?.done : _librarian.doneRequests;

        if (openList == null && _loading) {
          return const Center(child: AdaptiveSpinner(strokeWidth: 2.5));
        }

        final open = openList ?? const <Map<String, dynamic>>[];
        final done = doneList ?? const <Map<String, dynamic>>[];
        final activeCount = open.where((r) => kLibrarianActive.contains(r['state'])).length;
        final waitingCount = open.where((r) => r['state'] == 'not_found').length;
        final readyCount = done.where((r) => r['state'] == 'ready').length;
        final cancelledCount =
            done.where((r) => r['state'] == 'cancelled' || r['state'] == 'missing').length;

        final visibleOpen = switch (_filter) {
          'active' => open.where((r) => kLibrarianActive.contains(r['state'])).toList(),
          'waiting' => open.where((r) => r['state'] == 'not_found').toList(),
          _ => open,
        };
        final visibleDone = switch (_filter) {
          'ready' => done.where((r) => r['state'] == 'ready').toList(),
          _ => _hideCancelled
              ? done.where((r) => r['state'] != 'cancelled' && r['state'] != 'missing').toList()
              : done,
        };

        return RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 28 + MediaQuery.of(context).viewPadding.bottom),
            children: [
              if (_librarian.isAdmin) ...[
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'mine', label: Text('Mine')),
                    ButtonSegment(value: 'everyone', label: Text('Everyone\'s')),
                  ],
                  selected: {_who},
                  onSelectionChanged: (sel) {
                    setState(() {
                      _who = sel.first;
                      _filter = 'all';
                      _everyone = null;
                    });
                    _load();
                  },
                ),
                const SizedBox(height: 10),
              ],
              if (open.isNotEmpty || done.isNotEmpty) ...[
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _filterChip('all', 'All', open.length + done.length),
                      if (activeCount > 0) _filterChip('active', 'Active', activeCount),
                      if (waitingCount > 0) _filterChip('waiting', 'Still looking', waitingCount),
                      if (readyCount > 0) _filterChip('ready', 'Ready', readyCount),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],
              if (_filter != 'ready') ...[
                Text(
                  visibleOpen.isEmpty ? 'IN PROGRESS' : 'IN PROGRESS · ${visibleOpen.length}',
                  style: tt.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    letterSpacing: 0.8,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                if (visibleOpen.isNotEmpty)
                  ...visibleOpen.map((r) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _buildRequestCard(r),
                      ))
                else
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        children: [
                          Icon(Icons.inbox_rounded, size: 38, color: cs.onSurfaceVariant.withValues(alpha: 0.5)),
                          const SizedBox(height: 8),
                          Text(
                            _filter == 'all'
                                ? 'Nothing on the way right now.'
                                : 'No requests match this filter.',
                            style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                          ),
                          if (_filter == 'all') ...[
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: widget.onSwitchToFind,
                              icon: const Icon(Icons.search_rounded, size: 18),
                              label: const Text('Find an audiobook'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              ],
              if ((_filter == 'all' || _filter == 'ready') && done.isNotEmpty) ...[
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'FINISHED · ${visibleDone.length}',
                      style: tt.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        letterSpacing: 0.8,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (cancelledCount > 0 && _filter == 'all')
                      TextButton(
                        onPressed: () => setState(() => _hideCancelled = !_hideCancelled),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(
                          _hideCancelled ? 'Show $cancelledCount cancelled' : 'Hide cancelled',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (visibleDone.isEmpty)
                  Text('No finished requests in this view.', style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant))
                else
                  ...visibleDone.map((r) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _buildRequestCard(r),
                      )),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _filterChip(String id, String label, int count) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text('$label ($count)'),
        selected: _filter == id,
        onSelected: (_) => setState(() => _filter = id),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _buildRequestCard(Map<String, dynamic> r) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final book = r['book'] is Map ? Map<String, dynamic>.from(r['book'] as Map) : <String, dynamic>{};
    final title = (book['title'] ?? 'Untitled').toString();
    final line = librarianBookLine(book);
    final state = (r['state'] ?? '').toString();
    final id = r['id']?.toString() ?? '';
    final isOpen = kLibrarianOpen.contains(state);
    final itemId = r['library_item_id']?.toString();
    final opensBook = state == 'ready' && itemId != null && itemId.isNotEmpty;
    final greyed = state == 'cancelled' || state == 'missing';
    final spinning = kLibrarianActive.contains(state) && state != 'downloading';
    final canRetry = isOpen && (state == 'not_found' || (r['last_error']?.toString().isNotEmpty ?? false));
    final progress = librarianPercent(r['progress']);
    final busy = _busyIds.contains(id);

    final statusColor = state == 'ready'
        ? Colors.green
        : state == 'not_found'
            ? Colors.amber.shade400
            : kLibrarianActive.contains(state)
                ? cs.primary
                : cs.onSurfaceVariant;

    String statusText;
    if (state == 'downloading') {
      statusText = 'Downloading · $progress%';
    } else if (state == 'not_found') {
      final checked = librarianAgo(r['searched_at']);
      statusText = checked.isNotEmpty ? 'Still looking · checked $checked' : 'Still looking';
    } else if (state == 'ready') {
      final closed = librarianAgo(r['closed']);
      statusText = closed.isNotEmpty ? 'Ready to listen · $closed' : 'Ready to listen';
    } else if (state == 'cancelled' || state == 'missing') {
      final closed = librarianAgo(r['closed']);
      final base = kLibrarianStateText[state] ?? state;
      statusText = closed.isNotEmpty ? '$base · $closed' : base;
    } else {
      statusText = kLibrarianStateText[state] ?? state;
    }

    final metaParts = <String>[];
    if (r['origin'] == 'follow') {
      final f = _librarian.findFollowById(r['follow_id']?.toString());
      if (f != null) {
        final target = f['scope'] == 'series' ? f['series'] : f['author'];
        metaParts.add('From following $target');
      } else {
        metaParts.add('From a follow');
      }
    }
    if (_who == 'everyone' && r['user'] is Map && (r['user']['username']?.toString().isNotEmpty ?? false)) {
      metaParts.add('For ${r['user']['username']}');
    }
    if (isOpen) {
      final created = librarianAgo(r['created']);
      if (created.isNotEmpty) metaParts.add('Requested $created');
    }

    return Opacity(
      opacity: greyed ? 0.58 : 1.0,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: opensBook ? () => showBookDetailSheet(context, itemId) : null,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LibrarianCover(cover: book['cover'], title: title),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (line.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            line,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, fontSize: 11.5),
                          ),
                        ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (spinning)
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: AdaptiveSpinner(strokeWidth: 1.8, color: statusColor),
                            )
                          else
                            Icon(
                              switch (state) {
                                'ready' => Icons.check_circle_rounded,
                                'not_found' => Icons.schedule_rounded,
                                'cancelled' => Icons.block_rounded,
                                'missing' => Icons.error_outline_rounded,
                                _ => Icons.download_rounded,
                              },
                              size: 15,
                              color: statusColor,
                            ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              statusText,
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: statusColor),
                            ),
                          ),
                        ],
                      ),
                      if (state == 'downloading')
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: (progress / 100.0).clamp(0.03, 1.0),
                              minHeight: 4,
                            ),
                          ),
                        )
                      else if (spinning)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: const LinearProgressIndicator(minHeight: 4),
                          ),
                        ),
                      if (isOpen && (r['last_error']?.toString().isNotEmpty ?? false))
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Last problem: ${r['last_error']}. Server will try another download automatically.',
                            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, fontSize: 11.5),
                          ),
                        ),
                      if (metaParts.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            metaParts.join(' · '),
                            style: tt.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                              fontSize: 11,
                            ),
                          ),
                        ),
                      if (isOpen || opensBook) ...[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            if (opensBook)
                              FilledButton.icon(
                                onPressed: () => showBookDetailSheet(context, itemId),
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: const Icon(Icons.headphones_rounded, size: 15),
                                label: const Text('Listen', style: TextStyle(fontSize: 12)),
                              ),
                            if (canRetry)
                              FilledButton.tonalIcon(
                                onPressed: busy ? null : () => _retry(r),
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: const Icon(Icons.refresh_rounded, size: 15),
                                label: const Text('Retry', style: TextStyle(fontSize: 12)),
                              ),
                            if (isOpen)
                              OutlinedButton(
                                onPressed: busy ? null : () => _cancel(r),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: cs.error,
                                  side: BorderSide(color: cs.error.withValues(alpha: 0.45)),
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                child: const Text('Cancel', style: TextStyle(fontSize: 12)),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/* ─────────────────────────── FOLLOWING TAB ─────────────────────────── */

class _FollowingTab extends StatefulWidget {
  const _FollowingTab();

  @override
  State<_FollowingTab> createState() => _FollowingTabState();
}

class _FollowingTabState extends State<_FollowingTab> with AutomaticKeepAliveClientMixin {
  final _librarian = LibrarianService();
  bool _loading = false;
  bool _checkingAll = false;
  String _scopeFilter = 'all';
  final Map<String, String> _busy = {};

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!_librarian.signedIn) return;
    setState(() => _loading = true);
    try {
      await _librarian.loadFollows();
    } on LibrarianException catch (e) {
      if (mounted && !e.offline) {
        showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _name(Map<String, dynamic> f) =>
      ((f['scope'] == 'series' ? f['series'] : f['author']) ?? 'Unknown').toString();

  String _kind(Map<String, dynamic> f) {
    if (f['scope'] == 'series') {
      final a = (f['author'] ?? '').toString().trim();
      return a.isNotEmpty ? 'Series · $a' : 'Series · missing & new releases';
    }
    return 'Author · new releases';
  }

  String _checked(Map<String, dynamic> f) {
    final last = f['last_check'];
    if (last == null || last.toString().isEmpty) {
      final createdMs = librarianToMs(f['created']);
      final fresh = createdMs > 0 && DateTime.now().millisecondsSinceEpoch - createdMs < 5 * 60000;
      return fresh ? 'First check in a minute or two' : 'Not checked yet';
    }
    final res = (f['last_result'] ?? '').toString().trim();
    return 'Checked ${librarianAgo(last)}${res.isNotEmpty ? ' · $res' : ''}';
  }

  Future<void> _checkAll() async {
    final list = _librarian.follows;
    if (_checkingAll || list == null || list.isEmpty) return;
    Haptics.light();
    setState(() => _checkingAll = true);
    var ok = 0;
    try {
      for (final f in list) {
        try {
          await _librarian.checkFollow(f['id'].toString());
          ok++;
        } catch (_) {}
      }
      if (mounted && ok > 0) {
        showOverlayToast(
          context,
          'Checking $ok followed item${ok == 1 ? '' : 's'}. Anything new shows up in Requests.',
          icon: Icons.sync_rounded,
        );
        Future<void>.delayed(const Duration(seconds: 8), () {
          if (mounted) unawaited(_librarian.loadFollows().catchError((_) => <Map<String, dynamic>>[]));
        });
      }
    } finally {
      if (mounted) setState(() => _checkingAll = false);
    }
  }

  Future<void> _checkOne(Map<String, dynamic> f) async {
    final id = f['id'].toString();
    Haptics.light();
    setState(() => _busy[id] = 'check');
    try {
      await _librarian.checkFollow(id);
      if (mounted) {
        showOverlayToast(
          context,
          'Checking ${_name(f)} now. Anything new shows up in Requests.',
          icon: Icons.sync_rounded,
        );
        Future<void>.delayed(const Duration(seconds: 8), () {
          if (mounted) unawaited(_librarian.loadFollows().catchError((_) => <Map<String, dynamic>>[]));
        });
      }
    } on LibrarianException catch (e) {
      if (mounted) showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  Future<void> _unfollow(Map<String, dynamic> f) async {
    final id = f['id'].toString();
    final n = _name(f);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Stop following $n?'),
        content: const Text('Books already requested carry on. New ones won\'t be requested.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep following')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Unfollow')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy[id] = 'unfollow');
    try {
      await _librarian.unfollow(id);
      if (mounted) showOverlayToast(context, 'Stopped following $n', icon: Icons.bookmark_remove_rounded);
    } on LibrarianException catch (e) {
      if (mounted) showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return ListenableBuilder(
      listenable: _librarian,
      builder: (context, _) {
        final follows = _librarian.follows;
        if (follows == null && _loading) {
          return const Center(child: AdaptiveSpinner(strokeWidth: 2.5));
        }
        final list = follows ?? const <Map<String, dynamic>>[];
        if (list.isEmpty) {
          return RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                    child: Column(
                      children: [
                        Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Icon(Icons.bookmarks_rounded, size: 30, color: cs.primary),
                        ),
                        const SizedBox(height: 14),
                        Text('Not following anything yet', style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        Text(
                          'Open any book in your library and tap Follow series to auto-request missing and upcoming books, or Follow author for new releases.',
                          textAlign: TextAlign.center,
                          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.45),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        final seriesCount = list.where((f) => f['scope'] == 'series').length;
        final authorCount = list.where((f) => f['scope'] == 'author').length;
        final visible = _scopeFilter == 'all'
            ? list
            : list.where((f) => f['scope'] == _scopeFilter).toList();

        return RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 28 + MediaQuery.of(context).viewPadding.bottom),
            children: [
              Row(
                children: [
                  if (seriesCount > 0 && authorCount > 0)
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              label: Text('All (${list.length})'),
                              selected: _scopeFilter == 'all',
                              onSelected: (_) => setState(() => _scopeFilter = 'all'),
                              visualDensity: VisualDensity.compact,
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: Text('Series ($seriesCount)'),
                              selected: _scopeFilter == 'series',
                              onSelected: (_) => setState(() => _scopeFilter = 'series'),
                              visualDensity: VisualDensity.compact,
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: Text('Authors ($authorCount)'),
                              selected: _scopeFilter == 'author',
                              onSelected: (_) => setState(() => _scopeFilter = 'author'),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  if (list.length > 1)
                    FilledButton.tonalIcon(
                      onPressed: (_checkingAll || _loading) ? null : _checkAll,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: _checkingAll
                          ? const SizedBox(width: 14, height: 14, child: AdaptiveSpinner(strokeWidth: 1.8))
                          : const Icon(Icons.sync_rounded, size: 16),
                      label: Text(_checkingAll ? 'Checking…' : 'Check all', style: const TextStyle(fontSize: 12)),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              ...visible.map((f) {
                final id = f['id'].toString();
                final isSeries = f['scope'] == 'series';
                final busyKind = _busy[id];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: (isSeries ? cs.primary : cs.secondary).withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              isSeries ? Icons.collections_bookmark_rounded : Icons.person_rounded,
                              size: 20,
                              color: isSeries ? cs.primary : cs.secondary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_name(f), style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                                const SizedBox(height: 2),
                                Text(_kind(f), style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                                const SizedBox(height: 5),
                                Text(
                                  _checked(f),
                                  style: tt.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                                    fontSize: 11.5,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    FilledButton.tonalIcon(
                                      onPressed: busyKind != null ? null : () => _checkOne(f),
                                      style: FilledButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                        minimumSize: Size.zero,
                                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      icon: busyKind == 'check'
                                          ? const SizedBox(width: 14, height: 14, child: AdaptiveSpinner(strokeWidth: 1.8))
                                          : const Icon(Icons.refresh_rounded, size: 15),
                                      label: const Text('Check now', style: TextStyle(fontSize: 12)),
                                    ),
                                    OutlinedButton(
                                      onPressed: busyKind != null ? null : () => _unfollow(f),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: cs.error,
                                        side: BorderSide(color: cs.error.withValues(alpha: 0.45)),
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                        minimumSize: Size.zero,
                                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      child: const Text('Unfollow', style: TextStyle(fontSize: 12)),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
              const SizedBox(height: 8),
              Text(
                'To follow more, open any book in your library and tap Follow series or Follow author.',
                textAlign: TextAlign.center,
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
        );
      },
    );
  }
}

/* ─────────────────────────── NOTIFICATIONS TAB ─────────────────────────── */

class _NotificationsTab extends StatefulWidget {
  const _NotificationsTab();

  @override
  State<_NotificationsTab> createState() => _NotificationsTabState();
}

class _NotificationsTabState extends State<_NotificationsTab>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  final _librarian = LibrarianService();
  bool _loading = false;
  bool _busy = false;
  bool _ntfyInstalled = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_checkNtfy());
    }
  }

  Future<void> _checkNtfy() async {
    final installed = await _librarian.ntfyInstalled();
    if (mounted) setState(() => _ntfyInstalled = installed);
  }

  Future<void> _load() async {
    unawaited(_checkNtfy());
    if (!_librarian.signedIn) return;
    setState(() => _loading = true);
    try {
      final me = await _librarian.loadMe();
      final notif = me['notifications'] as Map<String, dynamic>?;
      if (notif != null && (notif['click_template']?.toString().isEmpty ?? true)) {
        unawaited(_librarian
            .saveNotifications({'click_template': kLibrarianClickTemplate})
            .catchError((_) => <String, dynamic>{}));
      }
    } on LibrarianException catch (e) {
      if (mounted && !e.offline) {
        showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save(Map<String, dynamic> patch) async {
    Haptics.light();
    setState(() => _busy = true);
    try {
      await _librarian.saveNotifications(patch);
    } on LibrarianException catch (e) {
      if (mounted) {
        showOverlayToast(
          context,
          e.offline ? 'Couldn\'t reach your server, so nothing changed.' : e.message,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _subscribe() async {
    setState(() => _busy = true);
    try {
      final how = await _librarian.subscribeInNtfy();
      if (mounted && how == 'install') {
        showOverlayToast(
          context,
          'Install ntfy, then come back and tap Open ntfy again.',
          icon: Icons.notifications_active_rounded,
        );
      }
    } on LibrarianException catch (e) {
      if (mounted) {
        showOverlayToast(
          context,
          e.offline ? 'Couldn\'t reach your server. Try again once it\'s back.' : e.message,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    setState(() => _busy = true);
    try {
      await _librarian.prepareNotifications();
      final ready = (_librarian.doneRequests ?? const [])
          .where((r) => r['state'] == 'ready' && (r['library_item_id']?.toString().isNotEmpty ?? false))
          .firstOrNull;
      final itemId = ready?['library_item_id']?.toString();
      await _librarian.sendTestNotification(itemId);
      if (mounted) {
        showOverlayToast(context, 'Test sent. It should arrive in a few seconds.', icon: Icons.notifications_active_rounded);
      }
    } on LibrarianException catch (e) {
      if (mounted) showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rotate() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Make a new feed link?'),
        content: const Text(
          'Your current ntfy subscription stops getting notifications. Then tap Open ntfy to subscribe again, and remove the old feed in ntfy.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Make a new link')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _librarian.saveNotifications({'rotate_topic': true});
      if (mounted) {
        showOverlayToast(
          context,
          'New feed link made. Now tap Open ntfy to subscribe again.',
          icon: Icons.autorenew_rounded,
        );
      }
    } on LibrarianException catch (e) {
      if (mounted) showOverlayToast(context, e.message, icon: Icons.error_outline_rounded);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return ListenableBuilder(
      listenable: _librarian,
      builder: (context, _) {
        final notif = _librarian.me?['notifications'] as Map<String, dynamic>?;
        if (notif == null && _loading) {
          return const Center(child: AdaptiveSpinner(strokeWidth: 2.5));
        }
        if (notif == null) {
          return RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Center(
                  child: Text(
                    'Pull down to load notification settings.',
                    style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          );
        }

        final enabled = notif['enabled'] == true;
        final clickTemplate = (notif['click_template'] ?? '').toString();
        final otherClick = clickTemplate.isNotEmpty && clickTemplate != kLibrarianClickTemplate;
        final feedTopic = (notif['subscribe_url'] ?? notif['ntfy_topic'] ?? '').toString();

        return RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 28 + MediaQuery.of(context).viewPadding.bottom),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: cs.primary.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(Icons.notifications_active_rounded, color: cs.primary, size: 22),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Get alerts on this phone', style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                                const SizedBox(height: 2),
                                Text(
                                  'Delivered via the free ntfy app — works even with Tailscale off and Absorb closed.',
                                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 24),
                      _stepRow(
                        cs,
                        done: _ntfyInstalled,
                        step: '1',
                        title: _ntfyInstalled ? 'ntfy app installed' : 'Install the ntfy app',
                        trailing: _ntfyInstalled
                            ? null
                            : FilledButton.tonal(
                                onPressed: _librarian.installNtfy,
                                child: const Text('Get ntfy', style: TextStyle(fontSize: 12)),
                              ),
                      ),
                      const Divider(height: 18),
                      _stepRow(
                        cs,
                        done: false,
                        step: '2',
                        title: 'Subscribe to your feed',
                        subtitle: 'Opens ntfy with your feed pre-filled. Tap Subscribe there.',
                        trailing: FilledButton(
                          onPressed: _busy ? null : _subscribe,
                          child: const Text('Open ntfy', style: TextStyle(fontSize: 12)),
                        ),
                      ),
                      const Divider(height: 18),
                      _stepRow(
                        cs,
                        done: false,
                        step: '3',
                        title: 'Check it works',
                        subtitle: 'Tapping a ready alert opens the book right in Absorb.',
                        trailing: FilledButton.tonal(
                          onPressed: (_busy || !enabled) ? null : _test,
                          child: const Text('Test', style: TextStyle(fontSize: 12)),
                        ),
                      ),
                      if (otherClick) ...[
                        const Divider(height: 20),
                        Text(
                          'Tapping a notification currently opens "$clickTemplate", not Absorb.',
                          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                        ),
                        const SizedBox(height: 6),
                        TextButton(
                          onPressed: _busy ? null : () => _save({'click_template': kLibrarianClickTemplate}),
                          child: const Text('Switch alerts to open Absorb instead'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'NOTIFY ME',
                style: tt.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  letterSpacing: 0.8,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    SwitchListTile(
                      title: const Text('Enable notifications', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(enabled ? 'On · alerts are active' : 'Off · nothing is sent'),
                      value: enabled,
                      onChanged: _busy ? null : (v) => _save({'enabled': v}),
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('Ready to listen'),
                      subtitle: const Text('Tap the alert to open the book directly'),
                      value: notif['on_ready'] == true,
                      onChanged: (_busy || !enabled) ? null : (v) => _save({'on_ready': v}),
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('Still looking'),
                      subtitle: const Text('Once per request, when nothing\'s been found yet'),
                      value: notif['on_not_found'] == true,
                      onChanged: (_busy || !enabled) ? null : (v) => _save({'on_not_found': v}),
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('Download problem'),
                      subtitle: const Text('Once per request while your server tries another'),
                      value: notif['on_failed'] == true,
                      onChanged: (_busy || !enabled) ? null : (v) => _save({'on_failed': v}),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'YOUR FEED',
                style: tt.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  letterSpacing: 0.8,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Anyone with your feed\'s link could read your notifications. If it might have leaked, generate a new one and subscribe again.',
                        style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (feedTopic.isNotEmpty)
                            FilledButton.tonalIcon(
                              onPressed: _busy
                                  ? null
                                  : () async {
                                      await Clipboard.setData(ClipboardData(text: feedTopic));
                                      if (context.mounted) {
                                        showOverlayToast(context, 'Copied feed topic to clipboard', icon: Icons.copy_rounded);
                                      }
                                    },
                              icon: const Icon(Icons.content_copy_rounded, size: 16),
                              label: const Text('Copy topic', style: TextStyle(fontSize: 12.5)),
                            ),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _rotate,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: cs.error,
                              side: BorderSide(color: cs.error.withValues(alpha: 0.45)),
                            ),
                            icon: const Icon(Icons.autorenew_rounded, size: 16),
                            label: const Text('New feed link', style: TextStyle(fontSize: 12.5)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _stepRow(
    ColorScheme cs, {
    required bool done,
    required String step,
    required String title,
    String? subtitle,
    Widget? trailing,
  }) {
    return Row(
      children: [
        Container(
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: done ? Colors.green.withValues(alpha: 0.2) : cs.onSurface.withValues(alpha: 0.08),
          ),
          child: Text(
            done ? '✓' : step,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: done ? Colors.green : cs.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              if (subtitle != null)
                Text(subtitle, style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
            ],
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          trailing,
        ],
      ],
    );
  }
}
