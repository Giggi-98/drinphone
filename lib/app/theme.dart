import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Token dello stile "Squillo": valori e regole in DESIGN.md, riferimento
/// grafico in docs/design/drin-design-system.html. Mai colori, misure di
/// testo o durate scritti a mano nei widget.
@immutable
class DrinColors extends ThemeExtension<DrinColors> {
  const DrinColors({
    required this.brand,
    required this.primary,
    required this.onPrimary,
    required this.ink,
    required this.muted,
    required this.ground,
    required this.surface,
    required this.raised,
    required this.panel,
    required this.line,
    required this.squillo,
    required this.onSquillo,
    required this.squilloLine,
    required this.free,
    required this.onFree,
    required this.freeText,
    required this.busy,
    required this.onBusy,
    required this.busyText,
    required this.away,
    required this.presenceAway,
    required this.presenceLunch,
    required this.presenceOffWork,
  });

  /// Logo, accenti grandi, selezione, focus.
  final Color brand;

  /// Pulsanti e testo d'azione; [onPrimary] sopra.
  final Color primary, onPrimary;
  final Color ink, muted;
  final Color ground, surface, raised, panel, line;

  /// Solo ciò che squilla. [squilloLine] per bordi e onde.
  final Color squillo, onSquillo, squilloLine;

  /// Libero / rispondi; [freeText] per testo verde su fondo chiaro.
  final Color free, onFree, freeText;

  /// Occupato / termina / errore.
  final Color busy, onBusy, busyText;

  /// In attesa, non raggiungibile, in corso (neutro).
  final Color away;

  /// Stati presenza distinti: assente (giallo-arancio), pausa pranzo (teal), fuori ufficio (indaco).
  final Color presenceAway, presenceLunch, presenceOffWork;

  // Nomi della prima palette, ancora usati dalle schermate da migrare.
  Color get side => surface;
  Color get card => raised;
  Color get field => raised;
  Color get border => line;
  Color get text => ink;
  Color get accent => primary;
  Color get keyBtn => panel;
  Color get avatar => panel;
  Color get ok => free;
  Color get okText => freeText;
  Color get ringing => squilloLine;

  static const light = DrinColors(
    brand: Color(0xFF1380C6),
    primary: Color(0xFF0E6BA8),
    onPrimary: Color(0xFFFFFFFF),
    ink: Color(0xFF0B2A43),
    muted: Color(0xFF4F6478),
    ground: Color(0xFFEEF3F7),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFF6F9FC),
    panel: Color(0xFFE3EAF0),
    line: Color(0xFFD3DFE8),
    squillo: Color(0xFFFFB800),
    onSquillo: Color(0xFF3D2C00),
    squilloLine: Color(0xFFB88300),
    free: Color(0xFF1A9E68),
    onFree: Color(0xFFFFFFFF),
    freeText: Color(0xFF137A50),
    busy: Color(0xFFDC3E43),
    onBusy: Color(0xFFFFFFFF),
    busyText: Color(0xFFB42318),
    away: Color(0xFF7C8B99),
    presenceAway: Color(0xFFD97706),
    presenceLunch: Color(0xFF0D9488),
    presenceOffWork: Color(0xFF5B5FC7),
  );

  static const dark = DrinColors(
    brand: Color(0xFF4BA9EC),
    primary: Color(0xFF4BA9EC),
    onPrimary: Color(0xFF06182A),
    ink: Color(0xFFE8F2FA),
    muted: Color(0xFF93AABD),
    ground: Color(0xFF0A1825),
    surface: Color(0xFF0F2233),
    raised: Color(0xFF14293C),
    panel: Color(0xFF1A3045),
    line: Color(0xFF1E3A52),
    squillo: Color(0xFFFFC53D),
    onSquillo: Color(0xFF2B1F00),
    squilloLine: Color(0xFFFFC53D),
    free: Color(0xFF3CCB8C),
    onFree: Color(0xFF06182A),
    freeText: Color(0xFF7FDDB0),
    busy: Color(0xFFFF6B6F),
    onBusy: Color(0xFF06182A),
    busyText: Color(0xFFFFA9AB),
    away: Color(0xFF7F93A6),
    presenceAway: Color(0xFFFFA940),
    presenceLunch: Color(0xFF2DD4BF),
    presenceOffWork: Color(0xFFA5A8FF),
  );

  @override
  DrinColors copyWith() => this;

  @override
  DrinColors lerp(DrinColors? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return DrinColors(
      brand: c(brand, other.brand),
      primary: c(primary, other.primary),
      onPrimary: c(onPrimary, other.onPrimary),
      ink: c(ink, other.ink),
      muted: c(muted, other.muted),
      ground: c(ground, other.ground),
      surface: c(surface, other.surface),
      raised: c(raised, other.raised),
      panel: c(panel, other.panel),
      line: c(line, other.line),
      squillo: c(squillo, other.squillo),
      onSquillo: c(onSquillo, other.onSquillo),
      squilloLine: c(squilloLine, other.squilloLine),
      free: c(free, other.free),
      onFree: c(onFree, other.onFree),
      freeText: c(freeText, other.freeText),
      busy: c(busy, other.busy),
      onBusy: c(onBusy, other.onBusy),
      busyText: c(busyText, other.busyText),
      away: c(away, other.away),
      presenceAway: c(presenceAway, other.presenceAway),
      presenceLunch: c(presenceLunch, other.presenceLunch),
      presenceOffWork: c(presenceOffWork, other.presenceOffWork),
    );
  }
}

/// Gli otto stili di testo (DESIGN.md §2). Font variabili inclusi nell'app:
/// il peso passa anche come asse `wght`, uguale su ogni piattaforma.
abstract final class DrinText {
  static const display = 'Bricolage Grotesque';
  static const ui = 'Onest';
  static const numbers = 'Red Hat Mono';

  static TextStyle _s(String f, double size, double line, int w) => TextStyle(
    fontFamily: f,
    fontSize: size,
    height: line / size,
    fontWeight: FontWeight.values[(w ~/ 100) - 1],
    fontVariations: [
      FontVariation('wght', w.toDouble()),
      if (f == display) FontVariation('opsz', size),
    ],
  );

  static final displayStyle = _s(display, 28, 34, 800);
  static final title = _s(display, 20, 26, 700);
  static final heading = _s(ui, 15, 20, 600);
  static final body = _s(ui, 14, 20, 400);
  static final detail = _s(ui, 12.5, 16, 400);
  static final label = _s(ui, 12, 16, 600);
  static final number = _s(
    numbers,
    13,
    18,
    500,
  ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
  static final numberLarge = _s(
    numbers,
    22,
    28,
    600,
  ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  /// Tastiera del telefono: numero composto e cifre dei tasti.
  static final numberDisplay = _s(
    numbers,
    30,
    36,
    500,
  ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
}

/// Griglia da 4 (DESIGN.md §3).
abstract final class DrinSpace {
  static const s1 = 4.0, s2 = 8.0, s3 = 12.0, s4 = 16.0, s5 = 24.0, s6 = 32.0;
}

/// Taglie semantiche per pulsanti e comandi a icona (sulla griglia da 4).
enum DrinButtonSize { xs, sm, md, lg }

/// Dimensioni e densità adattive dei pulsanti per tutta l'interfaccia.
///
/// Su puntatore (desktop / tablet con mouse) evita l'ingombro invisibile 48×48
/// di Material (`shrinkWrap`); su tocco (schermi < 600 px senza mouse)
/// espande i bersagli per garantire l'usabilità touch (DESIGN.md §3).
abstract final class DrinButtons {
  /// Vero quando il dispositivo usa input touch senza puntatore mouse attivo.
  static bool isTouch(BuildContext context) {
    if (RendererBinding.instance.mouseTracker.mouseIsConnected) return false;
    final size = MediaQuery.maybeSizeOf(context);
    return size != null && size.width < 600;
  }

  /// Diametro o altezza del pulsante sulla griglia da 4 (`24/32/36/44` desktop).
  static double sizeOf(
    BuildContext context,
    DrinButtonSize size, {
    bool? touch,
  }) {
    final t = touch ?? isTouch(context);
    return switch (size) {
      DrinButtonSize.xs => 24.0,
      DrinButtonSize.sm => t ? 36.0 : 32.0,
      DrinButtonSize.md => t ? 40.0 : 36.0,
      DrinButtonSize.lg => t ? 48.0 : 44.0,
    };
  }

  /// Dimensione dell'icona proporzionata alla taglia del pulsante.
  static double iconOf(DrinButtonSize size) => switch (size) {
    DrinButtonSize.xs => 14.0,
    DrinButtonSize.sm => 16.0,
    DrinButtonSize.md => 18.0,
    DrinButtonSize.lg => 20.0,
  };

  /// Spaziatura coerente fra bottoni adiacenti della stessa fila.
  static double gapOf(DrinButtonSize size) => switch (size) {
    DrinButtonSize.xs || DrinButtonSize.sm => DrinSpace.s1,
    DrinButtonSize.md || DrinButtonSize.lg => DrinSpace.s2,
  };

  /// Target di tocco adattivo: compatto su puntatore, ampio al tocco.
  static MaterialTapTargetSize tapTargetOf(
    BuildContext context, {
    bool shrinkWrap = false,
  }) => (!shrinkWrap && isTouch(context))
      ? MaterialTapTargetSize.padded
      : MaterialTapTargetSize.shrinkWrap;

  /// Sceglie la taglia ideale in base allo spazio reale e al numero di azioni.
  static DrinButtonSize adaptiveForWidth(
    double width, {
    int count = 1,
    bool compact = false,
  }) {
    if (compact) {
      if (count >= 3 && width < 260) return DrinButtonSize.xs;
      return DrinButtonSize.sm;
    }
    if ((count >= 3 && width < 260) || width < 210) {
      return DrinButtonSize.sm;
    }
    return DrinButtonSize.md;
  }

  /// Stile uniforme per `IconButton`, `IconButton.filled`, `filledTonal`, `outlined`.
  static ButtonStyle iconStyle(
    BuildContext context, {
    DrinButtonSize size = DrinButtonSize.md,
    Color? backgroundColor,
    Color? foregroundColor,
    Color? disabledBackgroundColor,
    Color? disabledForegroundColor,
    BorderSide? side,
    bool shrinkWrap = false,
  }) {
    final d = sizeOf(context, size);
    return IconButton.styleFrom(
      backgroundColor: backgroundColor,
      foregroundColor: foregroundColor,
      disabledBackgroundColor: disabledBackgroundColor,
      disabledForegroundColor: disabledForegroundColor,
      side: side,
      minimumSize: Size(d, d),
      maximumSize: Size(d, d),
      fixedSize: Size(d, d),
      iconSize: iconOf(size),
      padding: EdgeInsets.zero,
      tapTargetSize: tapTargetOf(context, shrinkWrap: shrinkWrap),
    );
  }
}

/// Raggi per ruolo (DESIGN.md §3).
abstract final class DrinRadius {
  static const control = 8.0, row = 10.0, panel = 14.0, sheet = 20.0;
  static const pill = 999.0;
}

/// Movimento (DESIGN.md §5). [of] azzera tutto con "riduci movimento".
abstract final class DrinMotion {
  static const fast = Duration(milliseconds: 120);
  static const base = Duration(milliseconds: 200);
  static const wide = Duration(milliseconds: 320);
  static const ring = Duration(milliseconds: 900);
  static const wave = Duration(milliseconds: 1600);
  static const curve = Curves.easeOutCubic;
  static const emphasized = Curves.easeInOutCubicEmphasized;

  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  static Duration of(BuildContext context, Duration d) =>
      reduced(context) ? Duration.zero : d;
}

/// Tema dell'interfaccia (Sistema, Scuro, Chiaro), commutabile al volo.
final appThemeMode = ValueNotifier<ThemeMode>(ThemeMode.system);

extension DrinColorsX on BuildContext {
  DrinColors get drin => Theme.of(this).extension<DrinColors>()!;
}

/// Scala dell'interfaccia su desktop (DESIGN.md §7): tutto (testo, icone,
/// spazi, colonne) cresce o cala con la larghezza della finestra, così la
/// finestra è sempre occupata per intero e i caratteri seguono la larghezza.
abstract final class DrinScale {
  /// Larghezza (pixel logici) a cui la scala è 1.
  static const base = 1366.0;
  static const min = 0.9, max = 1.3;

  static double of(double width) =>
      (width / base).clamp(min, max) * appZoom.value;

  /// Zoom utente (Ctrl +/−/0): passi del 10 %, da 70 % a 160 %.
  static const zoomMin = 0.7, zoomMax = 1.6, zoomStep = 0.1;
  static double clampZoom(double z) =>
      (z.clamp(zoomMin, zoomMax) * 10).roundToDouble() / 10;
}

/// Zoom dell'interfaccia scelto dall'utente, salvato con le impostazioni.
final appZoom = ValueNotifier<double>(1.0);

/// Applica [DrinScale] a [child]: lo impagina a `larghezza / k` e lo
/// ingrandisce di k, con MediaQuery coerente (dialoghi e menu inclusi).
class DrinScaled extends StatelessWidget {
  const DrinScaled({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final ground = Theme.of(context).scaffoldBackgroundColor;
    return SizedBox.expand(
      child: ColoredBox(
        color: ground,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final outer = constraints.hasBoundedWidth && constraints.hasBoundedHeight
                ? constraints.biggest
                : mq.size;
            final k = DrinScale.of(outer.width);
            if (k == 1 || outer.isEmpty) {
              return SizedBox.fromSize(size: outer, child: child);
            }
            final size = Size(outer.width / k, outer.height / k);
            return SizedBox.fromSize(
              size: outer,
              child: FittedBox(
                fit: BoxFit.fill,
                alignment: Alignment.topLeft,
                child: SizedBox.fromSize(
                  size: size,
                  child: MediaQuery(
                    data: mq.copyWith(
                      size: size,
                      devicePixelRatio: mq.devicePixelRatio * k,
                      padding: mq.padding / k,
                      viewPadding: mq.viewPadding / k,
                      viewInsets: mq.viewInsets / k,
                    ),
                    child: child,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

ThemeData buildTheme(Brightness b) {
  final c = b == Brightness.dark ? DrinColors.dark : DrinColors.light;
  TextStyle t(TextStyle s, Color color) => s.copyWith(color: color);
  return ThemeData(
    brightness: b,
    fontFamily: DrinText.ui,
    visualDensity: VisualDensity.standard,
    textTheme: TextTheme(
      displaySmall: t(DrinText.displayStyle, c.ink),
      headlineSmall: t(DrinText.displayStyle, c.ink),
      titleLarge: t(DrinText.title, c.ink),
      titleMedium: t(DrinText.heading, c.ink),
      titleSmall: t(DrinText.heading, c.ink),
      bodyLarge: t(DrinText.body, c.ink),
      bodyMedium: t(DrinText.body, c.ink),
      bodySmall: t(DrinText.detail, c.muted),
      labelLarge: t(DrinText.label, c.ink),
      labelMedium: t(DrinText.label, c.ink),
      labelSmall: t(DrinText.label, c.muted),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 400),
      textStyle: t(DrinText.detail, c.ink),
      decoration: BoxDecoration(
        color: c.raised,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(DrinRadius.control),
      ),
    ),
    colorScheme: ColorScheme.fromSeed(
      seedColor: c.brand,
      brightness: b,
      primary: c.primary,
      onPrimary: c.onPrimary,
      surface: c.surface,
      onSurface: c.ink,
      error: c.busy,
      onError: c.onBusy,
    ),
    scaffoldBackgroundColor: c.ground,
    dividerColor: c.line,
    extensions: [c],
    // Menu: stanno sopra (ombra), fondo `surface`, bordo `line`, raggio pannello.
    popupMenuTheme: PopupMenuThemeData(
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      textStyle: t(DrinText.body, c.ink),
      labelTextStyle: WidgetStatePropertyAll(t(DrinText.body, c.ink)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DrinRadius.panel),
        side: BorderSide(color: c.line),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DrinRadius.sheet),
      ),
      titleTextStyle: t(DrinText.title, c.ink),
      contentTextStyle: t(DrinText.body, c.ink),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.primary,
        foregroundColor: c.onPrimary,
        textStyle: DrinText.label.copyWith(fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DrinRadius.control),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.ink,
        side: BorderSide(color: c.line),
        textStyle: DrinText.label.copyWith(fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DrinRadius.control),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c.primary,
        textStyle: DrinText.label.copyWith(fontSize: 13),
      ),
    ),
    // Interruttori: pallino `onPrimary` su `primary` (il pallino scuro sul blu
    // si leggeva male), spento `muted` su `panel` con bordo `line`.
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.onPrimary : c.muted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.primary : c.panel,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.primary : c.line,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      width: 440,
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.surface,
      contentTextStyle: t(DrinText.body, c.ink),
      actionTextColor: c.primary,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DrinRadius.panel),
        side: BorderSide(color: c.line),
      ),
    ),
    // Cambio pagina in dissolvenza ([DrinMotion.base]), non scorrimento.
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
      },
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.raised,
      isDense: true,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DrinRadius.control),
        borderSide: BorderSide(color: c.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DrinRadius.control),
        borderSide: BorderSide(color: c.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DrinRadius.control),
        borderSide: BorderSide(color: c.brand, width: 2),
      ),
    ),
  );
}

/// Numeri e interni (DESIGN.md §2, `number`): Red Hat Mono, cifre tabulari.
const monoFont = DrinText.numbers;

TextStyle mono(Color color, {double size = 13, FontWeight? weight}) =>
    DrinText.number.copyWith(
      fontSize: size,
      color: color,
      fontWeight: weight ?? FontWeight.w500,
      fontVariations: [
        FontVariation('wght', (weight ?? FontWeight.w500).value.toDouble()),
      ],
    );
