import 'package:flutter/painting.dart';

/// Direction B ("Cover-led") design tokens, from the Tempo UI board
/// (`board.css` `.dB` and `board.js` `DIRS.B`).
///
/// This is the only place colours, type sizes, spacing, radii and component
/// dimensions are written down. Screens read them from here or from the
/// [ThemeData] built in `theme.dart`.
abstract final class TempoTokens {
  static const colors = TempoColors();
  static const colorsPureBlack = TempoColors.pureBlack();
  static const type = TempoType();
  static const space = TempoSpace();
  static const radius = TempoRadius();
  static const size = TempoSizes();
  static const shadow = TempoShadows();
  static const wash = TempoWash();
  static const motion = TempoMotion();
}

/// Colour tokens. The accent is not here: it comes from each cover (see
/// `accent.dart`) and falls back to [fallbackAccent].
///
/// The default palette is Dark grey, the page colour the owner chose instead
/// of near-black: a #121216 page with the panels stepping up from it.
/// [TempoColors.pureBlack] is the Appearance setting that swaps the surfaces
/// for darker ones; screens read the palette in effect through
/// `context.colors`.
class TempoColors {
  const TempoColors({
    this.bg = const Color(0xFF121216),
    this.surface1 = const Color(0xFF1C1C22),
    this.surface2 = const Color(0xFF26262E),
    this.surface3 = const Color(0xFF32323C),
    this.navSurface = const Color(0xFF22222A),
    this.miniBase = const Color(0xFF1A1A20),
  });

  /// Pure black background with the panels one step darker, for OLED.
  const TempoColors.pureBlack()
    : this(
        bg: const Color(0xFF000000),
        surface1: const Color(0xFF0C0C10),
        surface2: const Color(0xFF16161C),
        surface3: const Color(0xFF22222B),
        navSurface: const Color(0xFF121217),
        miniBase: const Color(0xFF0E0E12),
      );

  // Surfaces.
  final Color bg;
  final Color surface1;
  final Color surface2;
  final Color surface3;

  // Mockup-derived surfaces that are not in the colour swatch list: the
  // floating nav bar, and the base the mini player tints with the accent.
  final Color navSurface;
  final Color miniBase;

  // Text.
  final Color text = const Color(0xFFF5F5F7);
  final Color textSecondary = const Color(0xFFA1A1AA);

  /// Hints and numerals. Lifted a step from the board's #5E5E68 so it keeps
  /// 3:1 on the Dark grey page, as it had on the old near-black one.
  final Color textTertiary = const Color(0xFF62626C);

  // Accent. Text on an accent is [onAccentDark] or [white], whichever
  // contrasts more (see `onColorFor`).
  final Color fallbackAccent = const Color(0xFFFF5A36);
  final Color onAccentDark = const Color(0xFF0B0B0F);
  final Color white = const Color(0xFFFFFFFF);

  // Status.
  final Color danger = const Color(0xFFFF5C5C);
  final Color warn = const Color(0xFFFFB547);

  // Lines and overlays.
  final Color hairline = const Color(0x12FFFFFF); // white 7%
  final Color outline = const Color(0x29FFFFFF); // white 16% (board --line2)
  final Color scrim = const Color(0x99000000); // black 60%
  final Color scrimSoft = const Color(0x59000000); // black 35%
  final Color inverseSurface = const Color(0xFFEDEDED);
  final Color onInverseSurface = const Color(0xFF111111);

  /// Text drawn over a cover-tinted wash (board `opacity:.85` and `.75`).
  final Color onWash = const Color(0xD9F5F5F7);
  final Color onWashMuted = const Color(0xBFF5F5F7);
}

/// Type scale, size/line-height in sp. Titles use Space Grotesk, everything
/// else Inter. Both are bundled variable fonts, so each style names the
/// `wght` axis explicitly as well as the [FontWeight].
class TempoType {
  const TempoType();

  static const display = 'Space Grotesk';
  static const text = 'Inter';

  TextStyle get displayLarge => _s(display, 40, 44, 700, -0.025);
  TextStyle get titleLarge => _s(display, 28, 32, 700, -0.015);
  TextStyle get titleMedium => _s(display, 20, 26, 600, -0.01);
  TextStyle get titleSmall => _s(text, 16, 22, 600);
  TextStyle get body => _s(text, 15, 22, 400);
  TextStyle get bodySmall => _s(text, 13, 18, 400);

  /// Section and field labels. The board sets these in capitals; callers
  /// upper-case the string themselves (Flutter has no text-transform).
  TextStyle get label => _s(text, 12, 16, 600, 0.08);
  TextStyle get caption => _s(text, 11, 14, 500);

  /// Card and tile titles on the board use title-small sized text in the
  /// display family.
  TextStyle get cardTitle => _s(display, 16, 22, 600);

  /// Chips and buttons: 13 to 15 sp in the display family, semibold.
  TextStyle get button => _s(display, 15, 20, 600);
  TextStyle get chip => _s(text, 13, 18, 600);

  /// Numerals in rows, times, counters (tabular so they do not jitter).
  TextStyle get numeral => _s(text, 13, 18, 500, 0, true);

  List<TextStyle> get all => [
    displayLarge,
    titleLarge,
    titleMedium,
    titleSmall,
    body,
    bodySmall,
    label,
    caption,
    cardTitle,
    button,
    chip,
    numeral,
  ];

  static TextStyle _s(
    String family,
    double size,
    double line,
    int weight, [
    double trackingEm = 0,
    bool tabular = false,
  ]) {
    return TextStyle(
      fontFamily: family,
      fontSize: size,
      height: line / size,
      fontWeight: FontWeight.values[(weight ~/ 100) - 1],
      fontVariations: [FontVariation('wght', weight.toDouble())],
      letterSpacing: trackingEm == 0 ? null : trackingEm * size,
      fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
    );
  }
}

/// Spacing on an 8 pt grid. 4 and 12 are half steps for tight pairings
/// (icon next to text, stacked captions).
class TempoSpace {
  const TempoSpace();

  final double xxs = 4;
  final double xs = 8;
  final double sm = 12;
  final double md = 16;
  final double lg = 24;
  final double xl = 32;
  final double xxl = 48;

  List<double> get all => [xxs, xs, sm, md, lg, xl, xxl];
}

/// Corner radii: thumb 14, card 20, hero 28, pill.
class TempoRadius {
  const TempoRadius();

  final double thumb = 14;
  final double card = 20;
  final double hero = 28;

  /// The Album page's smaller cover.
  final double sleeve = 22;
  final double pill = 999;

  BorderRadius get thumbAll => BorderRadius.circular(thumb);
  BorderRadius get cardAll => BorderRadius.circular(card);
  BorderRadius get heroAll => BorderRadius.circular(hero);
  BorderRadius get sleeveAll => BorderRadius.circular(sleeve);
  BorderRadius get pillAll => BorderRadius.circular(pill);
  BorderRadius get sheetTop =>
      BorderRadius.vertical(top: Radius.circular(hero));
}

/// Component dimensions in dp, read off the B mockups.
class TempoSizes {
  const TempoSizes();

  /// Screen gutter. Covers bleed to the edge.
  final double gutter = 16;

  final double minTouch = 48;

  // Rows and covers.
  final double rowHeight = 68;
  final double rowCover = 52;
  final double miniCover = 48;
  final double queueCover = 44;
  final double avatar = 44;
  final double cardCover = 150;
  final double artistCircle = 72;
  final double mosaicSmall = 120;
  final double mosaicLarge = 210;

  /// The Album page's cover, and the height of its Play and Shuffle pills.
  final double albumCover = 150;
  final double pillHeight = 52;
  final double heroCardHeight = 196;
  final double artistFanCover = 150;
  final double artistFanCenterCover = 160;
  final double artistFanHeight = 250;

  /// Where the fanned covers sit: inset of the two side covers from the
  /// screen edge, and the top of each cover in the fan.
  final double artistFanInset = 40;
  final double artistFanSideTopLeft = 34;
  final double artistFanSideTopRight = 30;
  final double artistFanCenterTop = 56;
  final double washHeight = 420;
  final double albumHeaderHeight = 400;
  final double stateIconTile = 104;

  // Controls.
  final double buttonHeight = 48;
  final double buttonHeightLarge = 56;
  final double chipHeight = 36;
  final double fieldHeight = 56;
  final double fab = 56;
  final double playButton = 84;

  /// The player's play button in landscape, where the screen is short.
  final double playButtonCompact = 64;
  final double miniPlayButton = 40;
  final double appBarHeight = 56;
  final double navHeight = 64;
  final double navItem = 44;
  final double seekTrack = 8;
  final double seekThumb = 20;
  final double miniProgress = 3;
  final double listRow = 60;
  final double listRowTall = 64;
  final double swatch = 18;
  final double hairlineWidth = 1;
  final double spinnerStroke = 2;
  final double upNextCover = 40;

  /// How much narrower the player cover is while the Up next card shows.
  final double playerCoverShrink = 40;
  final double sheetHandleWidth = 36;
  final double sheetHandleHeight = 4;
  final double eqCurveHeight = 220;
  final double eqPoint = 9;
  final double eqLine = 3;
  final double eqDash = 4;
  final double eqDashGap = 6;
  final double eqBand = 60;

  // Icons.
  final double iconSmall = 18;
  final double icon = 24;
  final double iconMedium = 30;
  final double iconLarge = 40;
  final double iconPlay = 46;
  final double iconState = 48;
  final double iconPlaceholder = 24;
  final double numberColumn = 24;
  final double eqBarWidth = 3;
  final double eqBarGap = 2;
  final double eqBarsHeight = 14;
  final double stateButtonWidth = 220;

  /// Tilt of the two side covers in the artist fan, in radians (-8 and 7
  /// degrees on the board). Not a dp value, so not part of [all].
  final double artistFanTiltLeft = -0.14;
  final double artistFanTiltRight = 0.12;

  /// Placeholder note icon size as a fraction of the cover it sits in.
  /// Not a dp value, so it is not part of [all].
  final double placeholderIconFraction = 0.4;

  /// Height of the player and queue sheets as a share of the screen.
  final double playerSheetFraction = 0.95;
  final double queueSheetFraction = 0.9;

  /// How far the accent wash reaches down the Queue sheet.
  final double queueWashHeight = 360;

  /// Largest content width the layouts are drawn for. Wider windows centre
  /// the content instead of stretching covers.
  final double maxContentWidth = 600;

  /// The nav bar's width in landscape, where it sits beside the mini player
  /// instead of under it so the short screen keeps its height for content.
  final double navBarLandscapeWidth = 400;

  /// Largest width of the connect and sign-in forms on a wide screen.
  final double formMaxWidth = 480;

  /// The left pane of a detail page in landscape (cover, name, Play): this
  /// share of the screen's width, up to [sidePaneMaxWidth]. The share is not
  /// a dp value, so it is not part of [all].
  final double sidePaneFraction = 0.42;
  final double sidePaneMaxWidth = 360;

  /// The smallest the Album page's cover gets in landscape, where it shrinks
  /// to keep Play in view.
  final double albumCoverCompact = 96;

  List<double> get all => [
    gutter,
    minTouch,
    rowHeight,
    rowCover,
    miniCover,
    queueCover,
    avatar,
    cardCover,
    artistCircle,
    mosaicSmall,
    mosaicLarge,
    albumCover,
    pillHeight,
    heroCardHeight,
    artistFanCover,
    artistFanCenterCover,
    artistFanHeight,
    artistFanInset,
    artistFanSideTopLeft,
    artistFanSideTopRight,
    artistFanCenterTop,
    washHeight,
    queueWashHeight,
    albumHeaderHeight,
    stateIconTile,
    buttonHeight,
    buttonHeightLarge,
    chipHeight,
    fieldHeight,
    fab,
    playButton,
    playButtonCompact,
    miniPlayButton,
    appBarHeight,
    navHeight,
    navItem,
    seekTrack,
    seekThumb,
    miniProgress,
    listRow,
    listRowTall,
    swatch,
    hairlineWidth,
    spinnerStroke,
    upNextCover,
    playerCoverShrink,
    sheetHandleWidth,
    sheetHandleHeight,
    eqCurveHeight,
    eqPoint,
    eqLine,
    eqDash,
    eqDashGap,
    eqBand,
    iconSmall,
    icon,
    iconMedium,
    iconLarge,
    iconPlay,
    iconState,
    iconPlaceholder,
    maxContentWidth,
    navBarLandscapeWidth,
    formMaxWidth,
    sidePaneMaxWidth,
    albumCoverCompact,
  ];
}

/// Shadows from the mockups (`box-shadow` on covers and the nav bar).
class TempoShadows {
  const TempoShadows();

  List<BoxShadow> get cover => const [
    BoxShadow(color: Color(0x73000000), blurRadius: 24, offset: Offset(0, 10)),
  ];

  List<BoxShadow> get coverLarge => const [
    BoxShadow(color: Color(0x80000000), blurRadius: 60, offset: Offset(0, 24)),
  ];

  List<BoxShadow> get floating => const [
    BoxShadow(color: Color(0x80000000), blurRadius: 30, offset: Offset(0, 10)),
  ];
}

/// How strongly the accent washes the top of a screen (board `wash(h, k)`),
/// as an opacity of the accent colour.
class TempoWash {
  const TempoWash();

  /// The accent at no opacity: the far end of a fade that keeps its hue.
  final double transparent = 0;
  final double soft = 0.34;
  final double medium = 0.44;
  final double strong = 0.58;

  /// The Library's Deeper wash: [deepTop] of the accent at the top, [deepMid]
  /// at [deepMidStop] of [deepHeight], then nothing.
  final double deepHeight = 760;
  final double deepTop = 0.5;
  final double deepMid = 0.16;
  final double deepMidStop = 0.55;

  /// Share of the accent in tinted surfaces (mini player, playing row,
  /// top-result card) mixed over a dark base.
  final double tintSoft = 0.22;
  final double tintMini = 0.30;

  /// Icon tile behind a state-view icon (empty library, offline).
  final double tintTile = 0.16;

  /// A cover's loading tile: its accent mixed over the page colour, from
  /// [coverTileTop] at the top left to [coverTileBottom] at the bottom right
  /// (board E1).
  final double coverTileTop = 0.72;
  final double coverTileBottom = 0.38;
}

/// Animation timings. All of them become zero when motion is off (the
/// Appearance switch, or Android's Remove animations).
class TempoMotion {
  const TempoMotion();

  /// The accent glides to the next song's colour (board E2: about 0.4 s).
  final Duration accentGlide = const Duration(milliseconds: 400);

  /// A cover fades in over its colour tile once the image has decoded.
  final Duration coverFade = const Duration(milliseconds: 350);
}
