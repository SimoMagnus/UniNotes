import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../core/feedback/feedback_service.dart';
import '../core/feedback/motion.dart';
import '../core/theme/app_tokens.dart';

/// Fondo a strati dell'app: base lineare, luci di sezione e d'angolo, bordi
/// in ombra. Nel fondo non compare mai l'arancione.
class AppBackground extends StatelessWidget {
  const AppBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return CustomPaint(painter: _BackgroundPainter(t), child: child);
  }
}

class _BackgroundPainter extends CustomPainter {
  _BackgroundPainter(this.t);
  final AppTokens t;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: const Alignment(-0.07, -1),
          end: const Alignment(0.07, 1),
          colors: t.background,
          stops: const [0, 0.30, 0.55, 0.80, 1],
        ).createShader(rect),
    );
    // Luci ellittiche, proporzionate allo schermo (cerchio scalato).
    for (final l in t.lights) {
      final c = l.center.alongSize(size);
      final rx = l.radii.width * size.width;
      final ry = l.radii.height * size.height;
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.scale(rx, ry);
      canvas.drawCircle(
        Offset.zero,
        1,
        Paint()
          ..shader = RadialGradient(
            colors: [l.color, l.color.withValues(alpha: 0)],
            stops: const [0, 0.72],
          ).createShader(Rect.fromCircle(center: Offset.zero, radius: 1)),
      );
      canvas.restore();
    }
    if (t.vignette.a > 0) {
      canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(0, -0.1),
            radius: 1.05,
            colors: [t.vignette.withValues(alpha: 0), t.vignette],
            stops: const [0.52, 1],
          ).createShader(rect),
      );
    }
  }

  @override
  bool shouldRepaint(_BackgroundPainter old) => old.t != t;
}

/// Card di vetro: stesso materiale per tutte le card di una schermata, filo
/// di luce in alto e faretto interno. Sostituisce `Card` nelle schermate.
///
/// Il vetro non usa BackdropFilter: sul fondo a gradienti morbidi la
/// sfocatura non si vede e peserebbe sullo scorrimento dei telefoni.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.margin = const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    this.color,
    this.shape,
    this.clipBehavior = Clip.antiAlias,
    this.elevation,
    this.inner = false,
  });

  final Widget child;
  final EdgeInsetsGeometry? margin;

  /// Tinta aggiuntiva (es. stato) sopra il materiale.
  final Color? color;

  /// Accettato per compatibilità con `Card`: se ha un bordo colorato, lo usa.
  final ShapeBorder? shape;
  final Clip clipBehavior;
  final double? elevation;

  /// Card interna (riquadri dentro una card): materiale attenuato, raggio 16.
  final bool inner;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final radius = BorderRadius.circular(
      inner ? AppScale.radiusInner : AppScale.radiusCard,
    );
    final side = shape is RoundedRectangleBorder
        ? (shape! as RoundedRectangleBorder).side
        : null;
    final border = (side != null && side != BorderSide.none)
        ? side.color
        : (inner ? t.innerBorder : t.cardBorder);
    return Padding(
      padding: margin ?? EdgeInsets.zero,
      child: CustomPaint(
        painter: inner
            ? null
            : OutsetShadowPainter(
                t.cardShadows,
                radius,
                pixelRatio: MediaQuery.devicePixelRatioOf(context),
              ),
        child: ClipRRect(
          borderRadius: radius,
          clipBehavior: clipBehavior,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              color: inner ? t.innerCard : null,
              gradient: inner
                  ? null
                  : LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: t.cardGradient,
                      stops: const [0, 0.34, 0.66, 1],
                    ),
              border: Border.all(color: border),
            ),
            child: Stack(
              children: [
                if (!inner)
                  Positioned(
                    top: -34,
                    left: 0,
                    right: 0,
                    height: 150,
                    child: IgnorePointer(
                      child: Center(
                        child: SizedBox(
                          width: 250,
                          height: 150,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                colors: [
                                  t.spotlight,
                                  t.spotlight.withValues(alpha: 0),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (color != null)
                  Positioned.fill(
                    child: IgnorePointer(child: ColoredBox(color: color!)),
                  ),
                if (!inner && t.lightThread != null)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 1,
                    child: IgnorePointer(
                      child: FractionallySizedBox(
                        widthFactor: 0.68,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                t.lightThread!.withValues(alpha: 0),
                                t.lightThread!,
                                t.lightThread!.withValues(alpha: 0),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                Material(type: MaterialType.transparency, child: child),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Intestazione di una card: titolo piccolo (11, 600) e il simbolo
/// dell'area come filigrana a destra, mai sotto un testo o un pulsante.
class CardHeader extends StatelessWidget {
  const CardHeader({
    super.key,
    required this.title,
    this.icon,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 8, 6),
  });

  final String title;
  final IconData? icon;
  final Widget? trailing;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            // titoli delle card più grandi e leggibili (prima 11 px, grigi)
            child: Text(
              title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
                color: t.textPrimary,
              ),
            ),
          ),
          if (icon != null)
            Padding(
              padding: EdgeInsets.only(right: trailing == null ? 8 : 4),
              child: Icon(
                icon,
                size: 22,
                color: t.textPrimary.withValues(alpha: 0.18),
              ),
            ),
          // se il pulsante a destra è largo (caratteri grandi) cede
          // spazio invece di uscire dalla card
          if (trailing != null) Flexible(flex: 2, child: trailing!),
        ],
      ),
    );
  }
}

/// Anello di avanzamento (contenitore 94, spessore 9, estremità arrotondate,
/// partenza in alto). Azzurro: valore calcolato dalla macchina.
class ProgressRing extends StatelessWidget {
  const ProgressRing({
    super.key,
    required this.value,
    required this.label,
    this.caption,
    this.icon,
    this.size = 94,
  });

  /// 0–1 (oltre 1 l'anello resta pieno).
  final double value;
  final String label;
  final String? caption;
  final IconData? icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: RingPainter(
          // NaN (0/0 a monte) disegnerebbe un arco senza misura: anello vuoto
          value: value.isNaN ? 0 : value.clamp(0, 1).toDouble(),
          track: t.textPrimary.withValues(alpha: 0.09),
          colors: [const Color(0xFF0EA5E9), t.cyanBright],
        ),
        // Il testo sta in un riquadro dentro il bordo interno dell'anello
        // (raggio interno = 39,5/104 della misura): le sue diagonali restano
        // dentro il cerchio con un po' di margine. Se è più largo («100%»,
        // «150%», «1000%», caratteri grandi) si rimpicciolisce, non esce.
        child: Center(
          child: SizedBox(
            width: size * 0.56,
            height: size * 0.46,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) Icon(icon, size: 14, color: t.cyanSoft),
                  Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: t.textPrimary,
                    ),
                  ),
                  if (caption != null)
                    Text(
                      caption!,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(fontSize: 11, color: t.textMuted),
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

/// Anello di Design 3 (§7.2) su viewBox 104: raggio 44, spessore 9,
/// partenza in alto; usato anche dal timer grande della sessione Focus.
class RingPainter extends CustomPainter {
  RingPainter({required this.value, required this.track, required this.colors});
  final double value;
  final Color track;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 104;
    final stroke = 9 * scale;
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: 44 * scale,
    );
    canvas.drawArc(
      rect,
      0,
      math.pi * 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = track,
    );
    if (value <= 0) return;
    final sweep = math.pi * 2 * value;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi * 2,
        colors: colors,
        transform: const GradientRotation(-math.pi / 2),
      ).createShader(rect);
    // Bagliore leggero, non tagliato dal riquadro.
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = colors.last.withValues(alpha: 0.18)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawArc(rect, -math.pi / 2, sweep, false, paint);
  }

  @override
  bool shouldRepaint(RingPainter old) =>
      old.value != value || old.colors != colors;
}

/// Valore mancante: "- -", senza colore.
const String kMissing = '- -';

/// Pulsante flottante arancione: l'unico con l'alone, perché galleggia sul
/// contenuto; anello scuro per staccarlo dallo sfondo. Con la tastiera
/// aperta (telefono) si nasconde: salirebbe sopra campi e pulsanti.
class GlowFab extends StatefulWidget {
  const GlowFab({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.label,
    this.heroTag,
    this.tooltip,
  });

  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;
  final Object? heroTag;
  final String? tooltip;

  @override
  State<GlowFab> createState() => _GlowFabState();
}

class _GlowFabState extends State<GlowFab> with WidgetsBindingObserver {
  /// Solo icona mentre si scorre verso il basso (C-8): il pulsante intero
  /// copriva righe e bollini; torna intero risalendo o in cima.
  bool _compact = false;
  ScrollNotificationObserverState? _scrolls;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // gli scorrimenti del contenuto dello Scaffold (come per l'AppBar)
    final next = ScrollNotificationObserver.maybeOf(context);
    if (next != _scrolls) {
      _scrolls?.removeListener(_onScroll);
      _scrolls = next?..addListener(_onScroll);
    }
  }

  void _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return;
    bool? compact;
    if (n is UserScrollNotification) {
      compact = switch (n.direction) {
        ScrollDirection.reverse => true,
        ScrollDirection.forward => false,
        ScrollDirection.idle => null,
      };
    }
    // in cima torna intero (l'avviso del gesto arriva prima che la lista
    // si sposti: conta solo dopo, con gli aggiornamenti)
    if (n is ScrollUpdateNotification &&
        n.metrics.pixels <= n.metrics.minScrollExtent) {
      compact = false;
    }
    if (compact != null && compact != _compact && mounted) {
      setState(() => _compact = compact!);
    }
  }

  @override
  void dispose() {
    _scrolls?.removeListener(_onScroll);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // La tastiera cambia le misure della finestra.
  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // Misure della finestra, non del MediaQuery: lo Scaffold toglie la
    // tastiera da quello del suo contenuto.
    if (View.of(context).viewInsets.bottom > 0) return const SizedBox.shrink();
    final t = context.tokens;
    return Pressable(
      enabled: widget.onPressed != null,
      child: _fab(context, t),
    );
  }

  Widget _fab(BuildContext context, AppTokens t) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(32),
        // tema chiaro: alone più corto e niente anello (sul fondo chiaro
        // sembrava una seconda pillola sotto il pulsante)
        boxShadow: dark
            ? [
                BoxShadow(
                  color: t.orangeGradient[1].withValues(alpha: 0.55),
                  offset: const Offset(0, 14),
                  blurRadius: 30,
                  spreadRadius: -8,
                ),
                const BoxShadow(color: Color(0xA6030A16), spreadRadius: 6),
              ]
            : [
                BoxShadow(
                  color: t.orangeGradient[2].withValues(alpha: 0.38),
                  offset: const Offset(0, 8),
                  blurRadius: 20,
                  spreadRadius: -6,
                ),
                const BoxShadow(
                  color: Color(0x140F172A),
                  offset: Offset(0, 2),
                  blurRadius: 4,
                ),
              ],
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(32),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: t.orangeGradient,
            stops: const [0, 0.52, 1],
          ),
        ),
        // un solo pulsante (due insieme avrebbero lo stesso heroTag): il
        // passaggio è secco, senza animare la misura
        child: FloatingActionButton.extended(
          isExtended: !_compact,
          onPressed: widget.onPressed == null
              ? null
              : () {
                  // azione principale: vibrazione leggera (sul telefono)
                  AppFeedback.of(context).tap();
                  widget.onPressed!();
                },
          icon: widget.icon,
          label: widget.label,
          heroTag: widget.heroTag,
          // solo icona: il nome resta per il lettore di schermo
          tooltip:
              widget.tooltip ??
              (_compact
                  ? switch (widget.label) {
                      final Text t => t.data,
                      _ => null,
                    }
                  : null),
          backgroundColor: Colors.transparent,
        ),
      ),
    );
  }
}

/// Ombra solo all'esterno della forma (come `box-shadow` CSS): sotto una
/// card traslucida l'ombra non deve trasparire.
///
/// L'ombra vera (sfocatura sotto un ritaglio a cornice) si disegna una volta
/// sola in un'immagine «a nove parti» ([_ShadowNine]) e la card la stende
/// sulla sua misura: angoli uguali, lati allungati (lungo un lato dritto
/// l'ombra è la stessa in ogni punto), quindi l'aspetto non cambia (lo
/// controlla `glass_shadow_test.dart`). Disegnata a ogni fotogramma, la
/// sfocatura sotto il ritaglio pesava su ogni card: sul PC (06/11/2026,
/// grafica integrata) toglierla dimezzava il tempo dei fotogrammi delle
/// pagine che entrano (docs/personalizzazione.md, «Fluidità sul PC»).
class OutsetShadowPainter extends CustomPainter {
  OutsetShadowPainter(this.shadows, this.radius, {this.pixelRatio = 1});
  final List<BoxShadow> shadows;
  final BorderRadius radius;

  /// Pixel fisici per pixel logico (l'immagine dell'ombra si disegna a
  /// questa densità, nitida come prima).
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    if (shadows.isEmpty || size.isEmpty || !size.isFinite) return;
    final nine = _ShadowNine.of(shadows, radius, pixelRatio, size);
    if (nine == null) {
      paintOutsetShadows(canvas, Offset.zero & size, shadows, radius);
      return;
    }
    nine.paint(canvas, size);
  }

  @override
  bool shouldRepaint(OutsetShadowPainter old) =>
      !listEquals(old.shadows, shadows) ||
      old.radius != radius ||
      old.pixelRatio != pixelRatio;
}

/// Disegna le ombre [shadows] di [rect] (raggio [radius]) solo all'esterno
/// della forma, sotto un ritaglio a cornice: il modo diretto di prima, che
/// [OutsetShadowPainter] usa ancora quando l'immagine non si può fare (la
/// prova `glass_shadow_test.dart` lo confronta con l'immagine).
void paintOutsetShadows(
  Canvas canvas,
  Rect rect,
  List<BoxShadow> shadows,
  BorderRadius radius,
) {
  final rrect = radius.toRRect(rect);
  canvas.save();
  canvas.clipPath(
    Path.combine(
      PathOperation.difference,
      Path()..addRect(rect.inflate(_ShadowNine.extentOf(shadows) + 1)),
      Path()..addRRect(rrect),
    ),
  );
  for (final s in shadows) {
    canvas.drawRRect(
      rrect.shift(s.offset).inflate(s.spreadRadius),
      Paint()
        ..color = s.color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s.blurSigma),
    );
  }
  canvas.restore();
}

/// Ombra di una card già disegnata in un'immagine piccola (una card modello
/// larga e alta al massimo 2 × [_corner] + 1), da stendere con
/// `drawImageNine`. Una per ombra, raggio, densità e misura del modello,
/// tenute in memoria (poche: le card di una schermata hanno quasi tutte la
/// stessa).
class _ShadowNine {
  _ShadowNine._(this.image, this.extent, this.pixelRatio, this.template);

  final ui.Image image;

  /// Quanto l'ombra esce dalla card (pixel logici).
  final double extent;
  final double pixelRatio;

  /// Misura della card modello (pixel logici).
  final Size template;

  static const int _max = 40;
  static final _cache = <_NineKey, _ShadowNine>{};

  /// Fin dove arriva la sfocatura: 3 sigma oltre la forma spostata e
  /// allargata.
  static double extentOf(List<BoxShadow> shadows) {
    var e = 0.0;
    for (final s in shadows) {
      final v =
          s.blurSigma * 3 +
          math.max(0.0, s.spreadRadius) +
          math.max(s.offset.dx.abs(), s.offset.dy.abs());
      if (v > e) e = v;
    }
    return e.ceilToDouble() + 1;
  }

  /// Parte della card, da ogni bordo verso l'interno, in cui l'ombra cambia
  /// lungo il lato (angolo arrotondato più sfocatura, spostamento e
  /// allargamento): oltre, lungo il lato è uguale ovunque.
  static double _corner(List<BoxShadow> shadows, BorderRadius radius) {
    var r = 0.0;
    for (final c in [
      radius.topLeft,
      radius.topRight,
      radius.bottomLeft,
      radius.bottomRight,
    ]) {
      r = math.max(r, math.max(c.x, c.y));
    }
    var k = 0.0;
    for (final s in shadows) {
      final v =
          s.blurSigma * 3 +
          s.spreadRadius.abs() +
          math.max(s.offset.dx.abs(), s.offset.dy.abs());
      if (v > k) k = v;
    }
    return (r + k).ceilToDouble() + 1;
  }

  /// null se l'immagine non serve o non si può fare (ombra disegnata come
  /// prima).
  static _ShadowNine? of(
    List<BoxShadow> shadows,
    BorderRadius radius,
    double pixelRatio,
    Size size,
  ) {
    if (pixelRatio <= 0 || !pixelRatio.isFinite) return null;
    final k = _corner(shadows, radius);
    final full = 2 * k + 1;
    // lato più corto del modello: la card stessa (nessun allungamento)
    final tw = (math.min(size.width, full) * pixelRatio).floor();
    final th = (math.min(size.height, full) * pixelRatio).floor();
    if (tw < 1 || th < 1) return null;
    final key = _NineKey(shadows, radius, pixelRatio, tw, th);
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit; // usata di recente: in fondo
      return hit;
    }
    final made = _make(
      shadows,
      radius,
      pixelRatio,
      Size(tw / pixelRatio, th / pixelRatio),
    );
    _cache[key] = made;
    if (_cache.length > _max) {
      final old = _cache.keys.first;
      // le immagini già registrate nei disegni restano vive fino a quando
      // servono: qui si lascia solo questo riferimento
      _cache.remove(old)?.image.dispose();
    }
    return made;
  }

  static _ShadowNine _make(
    List<BoxShadow> shadows,
    BorderRadius radius,
    double pixelRatio,
    Size template,
  ) {
    final e = extentOf(shadows);
    final w = ((template.width + 2 * e) * pixelRatio).ceil();
    final h = ((template.height + 2 * e) * pixelRatio).ceil();
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..scale(pixelRatio);
    // come paintOutsetShadows, ma senza il ritaglio a cornice (sulla scheda
    // grafica un ritaglio di forma qualsiasi costa molto): le ombre intere,
    // poi la forma della card cancellata (stesso bordo sfumato del ritaglio)
    final rect = Offset(e, e) & template;
    final rrect = radius.toRRect(rect);
    for (final s in shadows) {
      c.drawRRect(
        rrect.shift(s.offset).inflate(s.spreadRadius),
        Paint()
          ..color = s.color
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, s.blurSigma),
      );
    }
    c.drawRRect(rrect, Paint()..blendMode = BlendMode.clear);
    final picture = rec.endRecording();
    final image = picture.toImageSync(w, h);
    picture.dispose();
    return _ShadowNine._(image, e, pixelRatio, template);
  }

  void paint(Canvas canvas, Size size) {
    final p = pixelRatio;
    // pixel centrale del modello: da lì in poi la card si allunga
    final cx = ((extent + template.width / 2) * p).floorToDouble();
    final cy = ((extent + template.height / 2) * p).floorToDouble();
    canvas.save();
    canvas.scale(1 / p);
    canvas.drawImageNine(
      image,
      Rect.fromLTWH(cx, cy, 1, 1),
      Rect.fromLTWH(
        -extent * p,
        -extent * p,
        (size.width + 2 * extent) * p,
        (size.height + 2 * extent) * p,
      ),
      Paint()..filterQuality = FilterQuality.low,
    );
    canvas.restore();
  }
}

/// Chiave di [_ShadowNine._cache]: ombre (per valore), raggio, densità e
/// misura del modello in pixel fisici.
@immutable
class _NineKey {
  const _NineKey(this.shadows, this.radius, this.pixelRatio, this.w, this.h);
  final List<BoxShadow> shadows;
  final BorderRadius radius;
  final double pixelRatio;
  final int w;
  final int h;

  @override
  bool operator ==(Object other) =>
      other is _NineKey &&
      other.w == w &&
      other.h == h &&
      other.pixelRatio == pixelRatio &&
      other.radius == radius &&
      listEquals(other.shadows, shadows);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(shadows), radius, pixelRatio, w, h);
}
