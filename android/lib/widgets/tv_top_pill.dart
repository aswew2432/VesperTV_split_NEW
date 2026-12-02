// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'phone_pill_bar.dart';

/// One slot of the [TvTopPill]: a tab (selected when it's the one on
/// screen) or a button (Search, Settings, More...). [onTap] gets the
/// slot's own context, for a menu that unrolls under it (More).
class TvPillItem {
  const TvPillItem({
    required this.id,
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.focusNode,
  });

  /// Stable id ('TV', 'search', 'more'...): keys the slot and its focus node.
  final String id;
  final IconData icon;
  final String label;
  final void Function(BuildContext slotContext) onTap;
  final bool selected;

  /// The node the TV home already keeps for this tab (so "focus the TV
  /// tab" works in both styles); null = the pill makes its own.
  final FocusNode? focusNode;
}

/// Home's own copy of the TV home's pill (Home is a page over it): its
/// slots, built with Home's context ([items]), and whether it slides away
/// while the remote is below it.
class TopPillSpec {
  const TopPillSpec({required this.items, this.slides = false, this.trailing});

  final List<TvPillItem> Function(BuildContext homeContext) items;
  final bool slides;

  /// Inside the pill after its slots (the clock).
  final Widget? trailing;
}

/// Settings > Appearance > Look > Main tabs > Top pill (owner, 2026-11-29:
/// "our left tab becomes a top pill style (similar to our bottom one on
/// phone) with all our left tab options sitting at the top scrollable if
/// too long"): the tabs column's entries in one pill along the top, the
/// phone pill's shape ([PhonePillShell]) with a remote's focus ring.
///
/// Its own [scope]: Left / Right move along it (stopping at the ends),
/// Down leaves it ([onDown]), Up does nothing. Landing in it with nothing
/// focused there yet focuses the selected slot.
class TvTopPill extends StatefulWidget {
  const TvTopPill({
    super.key,
    required this.items,
    required this.scope,
    this.onDown,
    this.onFocusChange,
    this.slotWidth = 72,
    this.trailing,
  });

  final List<TvPillItem> items;
  final FocusScopeNode scope;
  final VoidCallback? onDown;
  final ValueChanged<bool>? onFocusChange;
  final double slotWidth;

  /// Not focusable, inside the pill after the slots (the TV home's clock:
  /// beside the pill it pushed the pill off centre, owner 1077).
  final Widget? trailing;

  @override
  State<TvTopPill> createState() => _TvTopPillState();
}

class _TvTopPillState extends State<TvTopPill> {
  final _own = <String, FocusNode>{};
  final _scroll = ScrollController();

  FocusNode _nodeOf(TvPillItem item) =>
      item.focusNode ??
      _own.putIfAbsent(
        item.id,
        () => FocusNode(debugLabel: 'top-pill-${item.id}'),
      );

  @override
  void dispose() {
    for (final n in _own.values) {
      n.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  int get _focusedIndex => widget.items.indexWhere((i) => _nodeOf(i).hasFocus);

  void _focusAt(int index) {
    if (index < 0 || index >= widget.items.length) return;
    _nodeOf(widget.items[index]).requestFocus();
  }

  /// The scope itself took focus (nothing remembered yet): the selected
  /// slot, else the first.
  void _onScopeFocus(bool has) {
    widget.onFocusChange?.call(has);
    if (!has) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || FocusManager.instance.primaryFocus != widget.scope) {
        return;
      }
      final selected = widget.items.indexWhere((i) => i.selected);
      _focusAt(selected < 0 ? 0 : selected);
    });
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final at = _focusedIndex;
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (at > 0) _focusAt(at - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (at >= 0 && at < widget.items.length - 1) _focusAt(at + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (event is KeyDownEvent) widget.onDown?.call();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) return KeyEventResult.handled;
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return FocusScope(
      node: widget.scope,
      onFocusChange: _onScopeFocus,
      child: Focus(
        // Listen-only (CLAUDE.md §10): never a target itself.
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: PhonePillShell(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: SingleChildScrollView(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in widget.items)
                      _TvPillSlot(
                        key: ValueKey('top-pill-${item.id}'),
                        item: item,
                        node: _nodeOf(item),
                        width: widget.slotWidth,
                      ),
                  ],
                ),
              ),
            ),
            if (widget.trailing case final trailing?) trailing,
          ]),
        ),
      ),
    );
  }
}

class _TvPillSlot extends StatefulWidget {
  const _TvPillSlot({
    super.key,
    required this.item,
    required this.node,
    required this.width,
  });

  final TvPillItem item;
  final FocusNode node;
  final double width;

  @override
  State<_TvPillSlot> createState() => _TvPillSlotState();
}

class _TvPillSlotState extends State<_TvPillSlot> {
  bool _focused = false;

  void _onFocus(bool f) {
    setState(() => _focused = f);
    // Scrolled pill: bring the slot in (a jump, never an animation: §10).
    if (f) {
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: Duration.zero,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final item = widget.item;
    final lit = _focused || item.selected;
    return Semantics(
      selected: item.selected,
      button: true,
      label: item.label,
      child: RepaintBoundary(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            focusNode: widget.node,
            onTap: () => item.onTap(context),
            onFocusChange: _onFocus,
            borderRadius: BorderRadius.circular(26),
            focusColor: Colors.transparent,
            hoverColor: Colors.white10,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: widget.width,
              margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
              padding: const EdgeInsets.symmetric(vertical: 4),
              decoration: BoxDecoration(
                // The tab in use: a lighter bubble of the pill's glass,
                // not a grey one (owner's Apple TV photo, 2026-11-30).
                color: _focused
                    ? accent.withValues(alpha: 0.22)
                    : item.selected
                        ? Colors.white.withValues(alpha: 0.10)
                        : Colors.transparent,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(
                  color: _focused
                      ? accent
                      : item.selected
                          ? Colors.white.withValues(alpha: 0.18)
                          : Colors.transparent,
                  width: _focused ? 2 : 1,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    item.icon,
                    size: 20,
                    color: lit ? accent : Colors.white.withValues(alpha: 0.8),
                  ),
                  const SizedBox(height: 2),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        item.label,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          color: _focused
                              ? accent
                              : item.selected
                                  ? Colors.white
                                  : Colors.white70,
                          fontSize: 11,
                          fontWeight: lit ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
