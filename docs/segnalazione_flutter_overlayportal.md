# Segnalazione per Flutter: figli degli OverlayPortal senza genitore nell'albero semantico

Bozza della segnalazione per github.com/flutter/flutter (modello «Bug
report»), scritta il 06/12/2026. Il testo da incollare è in inglese, da
«Title» in giù. Non è ancora stata inviata. La riproduzione è verificata:
l'app minima qui sotto, compilata per Windows con Flutter 3.47.5, dà gli
errori del motore in tutti e quattro i casi. Contesto e correzioni nell'app:
docs/avvio_ed_errori.md, «Albero di accessibilità di Windows rotto fino alla
chiusura».

---

**Title:** [Windows/macOS/Linux] OverlayPortal overlay children are sent to the
engine without a parent in traversal order ("will not be in the tree and is
not the new root"); desktop accessibility tree stays broken until the app
exits

### Steps to reproduce

1. `flutter create --platforms=windows repro` and replace `lib/main.dart` with
   the code sample below.
2. `flutter build windows --debug`
3. Run `build\windows\x64\runner\Debug\repro.exe <scenario>` from a console,
   where `<scenario>` is `exclude`, `push`, `tooltips` or `retarget`.
   The sample calls `ensureSemantics()`, so no screen reader is needed.

### Expected results

No `accessibility_bridge.cc` errors; the overlay child of an `OverlayPortal`
is either part of the accessibility tree under a parent, or not sent at all.

### Actual results

The engine rejects semantics updates. Output of the four scenarios:

```
exclude:
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(114)] Failed to update ui::AXTree, error: 0 will not be in the tree and is not the new root

push:
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(114)] Failed to update ui::AXTree, error: 6 will not be in the tree and is not the new root
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(114)] Failed to update ui::AXTree, error: 5 will not be in the tree and is not the new root
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(114)] Failed to update ui::AXTree, error: 9 will not be in the tree and is not the new root

tooltips (after showing the 2nd and 3rd tooltip):
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(114)] Failed to update ui::AXTree, error: 7 will not be in the tree and is not the new root
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(114)] Failed to update ui::AXTree, error: 9 will not be in the tree and is not the new root

retarget (after the inner InkWell loses onTap while the tooltip shows):
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(114)] Failed to update ui::AXTree, error: Nodes left pending by the update: 6
[ERROR:flutter/shell/platform/common/accessibility_bridge.cc(65)] Failed to update ui::AXTree, error: Nodes left pending by the update: 6
```

Once one update is rejected, the bridge's `ui::AXTree` no longer matches the
framework: the framework considers the node sent, later updates list it as a
child, and every later update fails with `Nodes left pending by the update:
<id>`. In a real app this produced about 3,400 errors in a 6-minute session,
and the accessibility tree that a screen reader sees stays stale until the
app is closed. In the `exclude` case the very first update fails, so the tree
is never built at all.

### Analysis

All four cases come from the non-web "grafting" of `OverlayPortal` overlay
children in `SemanticsOwner.sendSemanticsUpdate` /
`SemanticsNode._updateChildrenInTraversalOrder` (#173005, relanded in
#178095). The overlay child's node (from `_RenderDeferredLayoutBox`, which
sets `traversalChildIdentifier`) is a hit-test child of the Overlay's node,
is always dropped from that node's `childrenInTraversalOrder`, and is added
to the children of the node that holds the matching
`traversalParentIdentifier`. The desktop bridge
(`shell/platform/common/accessibility_bridge.cc`) builds its tree from
`childrenInTraversalOrder` only.

1. **Traversal parent not in the tree** (`exclude`, `push`): if the node of
   the `OverlayPortal`'s `Semantics(traversalParentIdentifier: ...)` does not
   exist (`ExcludeSemantics`, `Offstage`, or the first frame of a pushed
   route, which the Navigator builds offstage for heroes), nobody lists the
   overlay child, but it is still serialized (`node._dirty &&
   node.attached`), with `traversalParent == -1`. `Slider` and `RangeSlider`
   keep their value-indicator `OverlayPortal` always shown, so any Slider
   inside an excluded or offstage subtree, or on a freshly pushed page,
   triggers this.
2. **Several traversal parents merged into one node** (`tooltips`): Tooltips
   without a semantics node of their own, under one container node. Only one
   of them becomes the registered traversal parent (the node seems to keep a
   single `traversalParentIdentifier`), so showing any other tooltip sends an
   overlay child with no parent.
3. **Traversal parent node replaced while the overlay is shown**
   (`retarget`): when the node holding the identifier changes (here the inner
   `InkWell` loses `onTap` and its semantics merge into the outer node), the
   bridge deletes the grafted overlay child together with the old parent
   node. The new parent lists the child, but the child is not dirty, so it is
   not sent again: `Nodes left pending`.

Related, from reading the same code: in `_addToUpdate`, for a traversal
parent with no hit-test children, `childrenInTraversalOrder =
Int32List(traversalChildren.length)` is filled only for attached children, so
detached ones leave `0` (the root id) in the list.

Possible directions: do not serialize an overlay child whose traversal parent
is not registered, not attached, or merged (or keep it under its hit-test
parent in that case); mark the traversal children dirty whenever their
traversal parent node changes; handle several identifiers absorbed into one
node.

**Workaround** used in our app: wrap subtrees that can be excluded or
offstage (hidden tabs, page transitions) in `Overlay.wrap(...)`, so overlay
children live inside the same subtree; give each Tooltip its own node with
`Semantics(container: true, child: Tooltip(...))`.

### Code sample

```dart
// Run the Windows build with one argument: exclude | push | tooltips | retarget
import 'dart:io';

import 'package:flutter/material.dart';

late final String scenario;

void main(List<String> args) {
  scenario = args.isEmpty ? 'exclude' : args.first;
  WidgetsFlutterBinding.ensureInitialized();
  WidgetsBinding.instance.ensureSemantics();
  stderr.writeln('REPRO scenario: $scenario');
  runApp(const ReproApp());
}

final navigatorKey = GlobalKey<NavigatorState>();

class ReproApp extends StatelessWidget {
  const ReproApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: navigatorKey,
    home: Scaffold(
      body: Center(
        child: switch (scenario) {
          'exclude' => const ExcludeSemanticsSlider(),
          'push' => const PushSliderPage(),
          'tooltips' => const SiblingTooltips(),
          'retarget' => const RetargetedTooltip(),
          _ => Text('unknown scenario $scenario'),
        },
      ),
    ),
  );
}

/// 1a. A Slider whose own semantics node is excluded. Slider keeps its
/// value-indicator OverlayPortal always shown.
class ExcludeSemanticsSlider extends StatelessWidget {
  const ExcludeSemanticsSlider({super.key});

  @override
  Widget build(BuildContext context) =>
      ExcludeSemantics(child: Slider(value: 0.5, onChanged: (_) {}));
}

/// 1b. Pushing a page that contains a Slider: the new route is built
/// offstage for one frame (hero measurement).
class PushSliderPage extends StatefulWidget {
  const PushSliderPage({super.key});

  @override
  State<PushSliderPage> createState() => _PushSliderPageState();
}

class _PushSliderPageState extends State<PushSliderPage> {
  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(seconds: 1), () {
      stderr.writeln('REPRO push');
      navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: Center(child: Slider(value: 0.5, onChanged: (_) {})),
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Text('home');
}

/// 2. Several Tooltips without a semantics node of their own, inside one
/// container node.
class SiblingTooltips extends StatefulWidget {
  const SiblingTooltips({super.key});

  @override
  State<SiblingTooltips> createState() => _SiblingTooltipsState();
}

class _SiblingTooltipsState extends State<SiblingTooltips> {
  final keys = [for (var i = 0; i < 3; i++) GlobalKey<TooltipState>()];

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(seconds: 1), () {
      for (var i = 0; i < keys.length; i++) {
        Future<void>.delayed(Duration(seconds: 2 * i), () {
          stderr.writeln('REPRO show tooltip $i');
          keys[i].currentState!.ensureTooltipVisible();
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    child: InkWell(
      onTap: () {},
      child: SizedBox(
        width: 300,
        height: 100,
        child: Row(
          children: [
            for (var i = 0; i < 3; i++)
              Expanded(
                child: Tooltip(
                  key: keys[i],
                  message: 'bar $i',
                  child: const ColoredBox(
                    color: Colors.blue,
                    child: SizedBox.expand(),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// 3. A Tooltip is showing while the node that holds its traversal parent
/// identifier changes (the inner InkWell loses onTap and merges into the
/// outer node).
class RetargetedTooltip extends StatefulWidget {
  const RetargetedTooltip({super.key});

  @override
  State<RetargetedTooltip> createState() => _RetargetedTooltipState();
}

class _RetargetedTooltipState extends State<RetargetedTooltip> {
  final tip = GlobalKey<TooltipState>();
  bool enabled = true;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(seconds: 1), () {
      stderr.writeln('REPRO show tooltip');
      tip.currentState!.ensureTooltipVisible();
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        stderr.writeln('REPRO disable inner onTap');
        setState(() => enabled = false);
        Future<void>.delayed(const Duration(milliseconds: 300), () {
          stderr.writeln('REPRO enable inner onTap');
          setState(() => enabled = true);
        });
      });
    });
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () {},
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            key: tip,
            message: 'Rename',
            showDuration: const Duration(seconds: 10),
            child: InkWell(
              onTap: enabled ? () {} : null,
              child: const Text('name'),
            ),
          ),
          const Text('62 KB'),
        ],
      ),
    ),
  );
}
```

### Flutter Doctor output

```
Flutter 3.47.5 • channel stable
Framework • revision 6a19cca564 • 2026-09-17
Engine • hash ab598368592da0064197e2bc15c7f5b0a2c6bb1f (revision af7e796e16)
Tools • Dart 3.13.4 • DevTools 2.60.0
Windows 11 Home 10.0.26300, x64
```

The problem is also visible on the framework side alone: a widget test with a
`SemanticsUpdateBuilder` spy that replays the bridge's rules
(`childrenInTraversalOrder` only, parent before child, every new node listed
by a parent) flags the same nodes in all four cases.
