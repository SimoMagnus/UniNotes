// Accessibility checks for Flutter screens. Copy into test/, then call checkScreen() for EVERY screen and
// EVERY surface that opens over it: dialogs, date and time pickers, menus, bottom sheets, snack bars, error states.
//
// What it proves, at one size and for the state you opened: no layout overflow, no text cut or split by its box at
// 100, 130 and 200%, tap targets of 48 dp with a name, text contrast, in light and dark theme.
// What it does not see: overlaps, text cut by a clip of your own, a button that does nothing, wrong names, reading
// order, announcements, keyboard, real screen readers. Look at the pictures and do the checks by hand.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Call once in setUpAll. Without it tests draw every letter as a wide square and report cuts that do not exist.
/// A language whose letters are in no loaded font is drawn as boxes: its contrast and cuts mean nothing.
/// Add your own families: {'Inter': ['assets/fonts/Inter-Regular.ttf']}.
Future<void> loadRealFonts([Map<String, List<String>> own = const {}]) async {
  final dir = Directory('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts');
  final here = {for (final f in dir.listSync()) f.uri.pathSegments.last.toLowerCase(): f.path};
  final all = {
    'Roboto': [
      for (final w in ['regular', 'medium', 'bold']) here['roboto-$w.ttf']!,
    ],
    'MaterialIcons': [here['materialicons-regular.otf']!],
    ...own,
  };
  for (final family in all.entries) {
    final loader = FontLoader(family.key);
    for (final file in family.value) {
      loader.addFont(File(file).readAsBytes().then((b) => ByteData.view(b.buffer)));
    }
    await loader.load();
  }
}

/// Text that does not fit in the box where it is painted. Catches what Flutter does not report as an overflow:
/// "12" shown as "1" in a date picker, a label clipped by a fixed height, an ellipsis.
List<String> cutTexts(WidgetTester tester) {
  final found = <String>[];
  void visit(RenderObject o) {
    if (o is RenderParagraph && o.hasSize && !o.size.isEmpty) {
      final text = o.text.toPlainText(includePlaceholders: false, includeSemanticsLabels: false).trim();
      if (text.isNotEmpty && _isIcon(o.text) == false) {
        final free = TextPainter(
          text: o.text,
          textDirection: o.textDirection,
          textScaler: o.textScaler,
          textAlign: o.textAlign,
          locale: o.locale,
          strutStyle: o.strutStyle,
        )..layout(maxWidth: o.softWrap ? o.size.width : double.infinity);
        final tooTall = free.height > o.size.height + 1;
        final tooWide = free.width > o.size.width + 1;
        final broken = _brokenWord(free, text, o.size.width);
        final outside = _clippedByAncestor(o);
        if (o.didExceedMaxLines || tooTall || tooWide || broken || outside) {
          final why = [
            if (o.didExceedMaxLines) 'too many lines',
            if (tooTall || tooWide) 'box too small',
            if (broken) 'word split',
            if (outside) 'clipped by its container',
          ].join(', ');
          found.add('"${text.length > 40 ? '${text.substring(0, 40)}…' : text}": $why');
        }
        free.dispose();
      }
    }
    if (o is RenderOffstage && o.offstage) return;
    o.visitChildren(visit); // not visitChildrenForSemantics: the days of the date picker are hidden there
  }

  visit(tester.binding.rootElement!.renderObject!);
  return found.toSet().toList();
}

bool _isIcon(InlineSpan span) {
  final family = span.style?.fontFamily ?? '';
  return family.contains('Icons') || family.contains('Symbols');
}

/// Chinese, Japanese, Korean and Thai break between any letters: there it proves nothing and is skipped.
final _noSpaces = RegExp(r'[\u0E00-\u0E7F\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]');

/// A single word wider than its box is broken in the middle: "Omogeneizz-ati", or "1" over "2".
bool _brokenWord(TextPainter painter, String text, double width) {
  if (_noSpaces.hasMatch(text)) return false;
  for (final word in text.split(RegExp(r'[\s\-/]+'))) {
    final one = TextPainter(
      text: TextSpan(text: word, style: painter.text!.style),
      textDirection: painter.textDirection,
      textScaler: painter.textScaler,
    )..layout();
    final wide = one.width > width + 1;
    one.dispose();
    if (wide) return true;
  }
  return false;
}

/// Part of the text lies outside a clipping or fixed box that is not a scroll view.
bool _clippedByAncestor(RenderParagraph p) {
  final box = p.localToGlobal(Offset.zero) & p.size;
  RenderObject? a = p.parent;
  while (a != null) {
    if (a is RenderAbstractViewport) return false;
    if (a is RenderConstrainedBox && a.hasSize && a.additionalConstraints.isTight) {
      final b = a.localToGlobal(Offset.zero) & a.size;
      if (box.height > b.height + 1 || box.width > b.width + 1) return true;
    }
    a = a.parent;
  }
  return false;
}

/// Runs [open] on a fresh [app] for every combination and checks the result.
/// [open] brings the app to the surface to check (tap, scroll, open the dialog).
Future<void> checkScreen(
  WidgetTester tester, {
  required Widget Function(ThemeMode mode) app,
  Future<void> Function(WidgetTester tester)? open,
  Size size = const Size(360, 640),
  List<double> scales = const [1.0, 1.3, 2.0],
  List<ThemeMode> modes = const [ThemeMode.light, ThemeMode.dark],
  bool contrast = true,
  bool targets = true,
  bool settle = true, // false where something never stops moving (spinner, running timer)
}) async {
  final semantics = tester.ensureSemantics();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  final problems = <String>[];
  Future<void> rest() async {
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
  }

  for (final mode in modes) {
    for (final scale in scales) {
      final at = '${mode.name} ${(scale * 100).round()}%';
      tester.platformDispatcher.textScaleFactorTestValue = scale; // as the phone does it
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app(mode));
      await rest();
      await open?.call(tester);
      await rest();
      for (Object? e = tester.takeException(); e != null; e = tester.takeException()) {
        problems.add('$at: ${e.toString().split('\n').first}');
      }
      problems.addAll(cutTexts(tester).map((t) => '$at: cut text $t'));
      for (final g in [
        if (targets) androidTapTargetGuideline,
        labeledTapTargetGuideline,
        if (contrast) textContrastGuideline,
      ]) {
        final r = await g.evaluate(tester);
        if (!r.passed) problems.add('$at: ${g.description}: ${r.reason?.split('\n').first}');
      }
    }
  }
  semantics.dispose();
  expect(problems, isEmpty, reason: problems.join('\n'));
}

/// Two taps 120 ms apart on the same point. Afterwards check that only ONE thing happened and that nothing on the
/// page that came up under the finger was pressed.
Future<void> doubleTap(WidgetTester tester, Finder button) async {
  final where = tester.getCenter(button);
  await tester.tapAt(where);
  await tester.pump(const Duration(milliseconds: 120));
  await tester.tapAt(where);
  await tester.pumpAndSettle();
}

/// True if [message] is wholly on the screen now, without scrolling, and nothing covers its centre.
bool isVisibleNow(WidgetTester tester, Finder message) {
  if (message.evaluate().isEmpty) return false;
  final screen = Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);
  final r = tester.getRect(message.first);
  if (r.top < screen.top || r.bottom > screen.bottom || r.left < screen.left || r.right > screen.right) return false;
  final hit = HitTestResult();
  tester.binding.hitTestInView(hit, r.center, tester.view.viewId);
  final target = tester.renderObject(message.first);
  for (final e in hit.path) {
    for (RenderObject? o = e.target is RenderObject ? e.target as RenderObject : null; o != null; o = o.parent) {
      if (o == target) return true;
    }
  }
  return false;
}

/// Names that a screen reader would read for everything that can be pressed, in the order of the tree
/// (not always the reading order). Read the list aloud:
/// each line must say what the control does without seeing the screen.
List<String> tappableNames(WidgetTester tester) {
  final out = <String>[];
  void walk(SemanticsNode n) {
    final d = n.getSemanticsData();
    if (d.hasAction(SemanticsAction.tap)) {
      out.add([d.label, d.tooltip, d.value, d.hint].where((s) => s.isNotEmpty).join(' | '));
    }
    n.visitChildren((c) {
      walk(c);
      return true;
    });
  }

  final root = tester.binding.renderViews.first.owner?.semanticsOwner?.rootSemanticsNode;
  if (root != null) walk(root);
  return out;
}
