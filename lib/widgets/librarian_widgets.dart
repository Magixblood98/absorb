import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../screens/librarian_screen.dart';
import '../services/librarian_service.dart';
import '../utils/haptics.dart';
import 'expressive.dart';
import 'overlay_toast.dart';

/// Book cover thumbnail for Librarian items, with a cloth-colored initials
/// placeholder while loading or when no cover URL is available.
class LibrarianCover extends StatelessWidget {
  final dynamic cover;
  final String title;
  final double width;
  final double height;
  final double radius;

  const LibrarianCover({
    super.key,
    required this.cover,
    required this.title,
    this.width = 48,
    this.height = 68,
    this.radius = 10,
  });

  @override
  Widget build(BuildContext context) {
    final lib = LibrarianService();
    final url = lib.coverUrl(cover);
    final placeholder = _placeholder();

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: width,
        height: height,
        child: url != null
            ? CachedNetworkImage(
                imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
                imageUrl: url,
                httpHeaders: lib.coverHeaders,
                fit: BoxFit.cover,
                placeholder: (_, __) => placeholder,
                errorWidget: (_, __, ___) => placeholder,
              )
            : placeholder,
      ),
    );
  }

  Widget _placeholder() {
    final color = librarianClothColor(title);
    final abbr = librarianInitials(title);
    return Container(
      color: color,
      alignment: Alignment.center,
      child: abbr.isNotEmpty
          ? Text(
              abbr,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.9),
                fontSize: width * 0.34,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            )
          : Icon(
              Icons.menu_book_rounded,
              color: Colors.white.withValues(alpha: 0.7),
              size: width * 0.45,
            ),
    );
  }
}

/// Compact header button that opens the Librarian screen and shows a live badge
/// when requests are in progress.
class LibrarianHeaderButton extends StatelessWidget {
  const LibrarianHeaderButton({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    if (!auth.isAuthenticated || auth.isBookOrbit) return const SizedBox.shrink();
    final lib = LibrarianService();
    return ListenableBuilder(
      listenable: lib,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final openCount = lib.openCount;
        final active = lib.activeCount > 0;
        return Tooltip(
          message: openCount > 0
              ? 'Librarian ($openCount request${openCount == 1 ? '' : 's'})'
              : 'Librarian',
          child: Material(
            color: active
                ? cs.primary.withValues(alpha: 0.14)
                : cs.onSurface.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(20),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                Haptics.light();
                LibrarianScreen.open(context, initialTab: openCount > 0 ? 1 : 0);
              },
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: active
                        ? cs.primary.withValues(alpha: 0.35)
                        : cs.onSurface.withValues(alpha: 0.08),
                  ),
                ),
                child: SizedBox(
                  height: 20,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.travel_explore_rounded,
                        size: 16,
                        color: active ? cs.primary : cs.onSurfaceVariant,
                      ),
                      if (openCount > 0) ...[
                        const SizedBox(width: 4),
                        Text(
                          '$openCount',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: active ? cs.primary : cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Follow-series and follow-author pills shown on a book's detail sheet.
/// Hides itself automatically when offline or if the server has no Librarian.
class LibrarianFollowButtons extends StatefulWidget {
  final String libraryItemId;

  const LibrarianFollowButtons({super.key, required this.libraryItemId});

  @override
  State<LibrarianFollowButtons> createState() => _LibrarianFollowButtonsState();
}

class _LibrarianFollowButtonsState extends State<LibrarianFollowButtons> {
  Map<String, dynamic>? _info;
  String? _busyScope;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant LibrarianFollowButtons oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryItemId != widget.libraryItemId) {
      _load();
    }
  }

  Future<void> _load() async {
    final auth = context.read<AuthProvider>();
    if (!auth.isAuthenticated || auth.isBookOrbit) return;
    final lib = LibrarianService();
    lib.bindAuth(auth);
    final id = widget.libraryItemId;
    try {
      final info = await lib.itemFollow(id);
      if (mounted && widget.libraryItemId == id) {
        setState(() => _info = info);
      }
    } catch (_) {
      // Offline or no Librarian on this server: keep hidden.
    }
  }

  Future<void> _toggle(String scope) async {
    final info = _info;
    if (info == null || _busyScope != null) return;
    Haptics.light();
    final key = '${scope}_follow';
    final current = info[key] as Map<String, dynamic>?;
    final name = (scope == 'series' ? info['series'] : info['author'])?.toString() ?? '';

    if (current == null) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Follow $name?'),
          content: Text(
            scope == 'series'
                ? 'Every released book in the series that isn\'t in your library will be requested now, and new ones when they come out.'
                : 'New audiobooks by $name will be requested when they come out. Books already out aren\'t requested.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Follow'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() => _busyScope = scope);
    final lib = LibrarianService();
    try {
      if (current != null) {
        await lib.unfollow(current['id'].toString());
        if (!mounted) return;
        setState(() => _info = {...info, key: null});
        showOverlayToast(context, 'Stopped following $name', icon: Icons.bookmark_remove_rounded);
      } else {
        final follow = await lib.follow({
          'library_item_id': widget.libraryItemId,
          'scope': scope,
        });
        if (!mounted) return;
        if (follow['id'] != null) {
          setState(() => _info = {...info, key: follow});
        } else {
          unawaited(_load());
        }
        showOverlayToast(
          context,
          scope == 'series'
              ? 'Following $name. Missing books show up in Librarian → Requests.'
              : 'Following $name. New releases will be requested when they come out.',
          icon: Icons.check_circle_outline_rounded,
        );
      }
    } on LibrarianException catch (e) {
      if (mounted) {
        showOverlayToast(
          context,
          e.offline ? 'Couldn\'t reach your server.' : e.message,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _busyScope = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    if (info == null) return const SizedBox.shrink();
    final series = (info['series'] ?? '').toString().trim();
    final author = (info['author'] ?? '').toString().trim();
    if (series.isEmpty && author.isEmpty) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final seriesFollow = info['series_follow'] != null;
    final authorFollow = info['author_follow'] != null;

    Widget pill({
      required String scope,
      required bool active,
      required IconData icon,
      required String label,
    }) {
      final isBusy = _busyScope == scope;
      return Material(
        color: active
            ? cs.primary.withValues(alpha: 0.16)
            : cs.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _busyScope != null ? null : () => _toggle(scope),
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: active
                    ? cs.primary.withValues(alpha: 0.4)
                    : cs.onSurface.withValues(alpha: 0.12),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isBusy)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: AdaptiveSpinner(strokeWidth: 1.8, color: cs.primary),
                  )
                else
                  Icon(
                    active ? Icons.check_rounded : icon,
                    size: 16,
                    color: active ? cs.primary : cs.onSurfaceVariant,
                  ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: active ? cs.primary : cs.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (series.isNotEmpty)
            pill(
              scope: 'series',
              active: seriesFollow,
              icon: Icons.bookmark_add_outlined,
              label: seriesFollow ? 'Following · $series' : 'Follow series · $series',
            ),
          if (author.isNotEmpty)
            pill(
              scope: 'author',
              active: authorFollow,
              icon: Icons.person_add_alt_1_outlined,
              label: authorFollow ? 'Following $author' : 'Follow $author',
            ),
        ],
      ),
    );
  }
}
