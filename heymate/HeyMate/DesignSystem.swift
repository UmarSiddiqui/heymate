//
//  DesignSystem.swift
//  HeyMate
//
//  Centralized design system. HeyMate lives in the notch, so every surface
//  is as quiet as the hardware around it: matte black in dark mode, clean
//  white in light, lit by one color — the buddy's theme color.
//
//  Palette: true neutrals with no hue cast, layered by lightness only, and
//  the user-picked buddy color as the single accent. Semantic colors stay
//  semantic. `warmth` is a decorative lilac kept for illustration — never
//  status, never chrome.
//
//  Type: native system text keeps every surface compact and consistent. See `DS.Fonts`.
//
//  All colors, button styles, and interaction states are defined here as
//  the single source of truth.
//

import SwiftUI
import AppKit

private struct WorkspaceGradientHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var workspaceGradientHeight: CGFloat {
        get { self[WorkspaceGradientHeightKey.self] }
        set { self[WorkspaceGradientHeightKey.self] = newValue }
    }
}

/// Each pane samples the same window-sized gradient, so opaque pane fills
/// cannot restart the fade or introduce a seam at the sidebar/footer joins.
struct WorkspaceBackground: View {
    static let coordinateSpace = "heymate.workspace-background"
    @Environment(\.workspaceGradientHeight) private var height

    var body: some View {
        Group {
            if height > 0 {
                GeometryReader { proxy in
                    ZStack(alignment: .top) {
                        // Deep at the top, easing into the charcoal the
                        // transcript sits on, then a touch darker at the
                        // floor so the composer has somewhere to rest.
                        LinearGradient(stops: HeyMatePalette.workspaceStops,
                                       startPoint: .top, endPoint: .bottom)
                        // A faint sheen along the top edge, like light on matte paint.
                        LinearGradient(colors: [Color.white.opacity(0.035), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: min(height * 0.35, 280))
                    }
                    .frame(width: proxy.size.width, height: height)
                    .offset(y: -proxy.frame(in: .named(Self.coordinateSpace)).minY)
                }
                .clipped()
            } else {
                DS.Colors.homeBackground
            }
        }
        .overlay(WorkspaceGrain())
        // The canvas: a faint dot grid, like the notch home and the Today deck.
        .overlay(NotchDotGrid(color: Color.white.opacity(0.13), spacing: 18, radius: 1.0))
        // A black wash over it, deeper at the edges, so text and cards stay
        // the clearest thing on the page.
        .overlay(
            RadialGradient(colors: [Color.black.opacity(0.10), Color.black.opacity(0.42)],
                           center: .center, startRadius: 80, endRadius: 900)
        )
        .allowsHitTesting(false)
    }
}

/// A fine, fixed film grain over the matte background. Neutral, and too
/// faint to read as texture; it keeps large dark fills from banding.
struct WorkspaceGrain: View {
    private static let tile: CGImage? = {
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        var seed: UInt32 = 0x9E37_79B9
        for index in 0..<(side * side) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let level = UInt8(truncatingIfNeeded: seed >> 24)
            // Premultiplied white at a low, varying alpha.
            let alpha = UInt8(Int(level) * 9 / 255)
            pixels[index * 4] = alpha
            pixels[index * 4 + 1] = alpha
            pixels[index * 4 + 2] = alpha
            pixels[index * 4 + 3] = alpha
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()

    var body: some View {
        if let tile = Self.tile {
            Image(decorative: tile, scale: 2)
                .resizable(resizingMode: .tile)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Design System Namespace

/// The top-level namespace for all design system tokens.
/// Usage: `DS.Colors.background`, `DS.Colors.accent`, etc.
enum DS {

    // MARK: - Color Tokens

    enum Colors {

        /// Chat surfaces stay quiet behind the sculpted companion.
        static let homeBackground = HeyMatePalette.workspace
        static let homeRail = HeyMatePalette.rail
        /// Ink on the accent glass: the accent pressed deep, so glyphs stay
        /// in the buddy's color family whichever accent is picked.
        static var glassInk: Color { AppTheme.color.blendedWithBlack(fraction: 0.7) }

        // ── Backgrounds ──────────────────────────────────────────────
        // Near-black surfaces in the notch's family, with lighter wells and cards.
        // Hardware-attached notch surfaces keep their explicit black fill.

        /// The deepest background — used for the main app window fill.
        static let background = HeyMatePalette.workspace

        /// First elevation layer — used for cards, sidebar, top bar backgrounds.
        static let surface1 = HeyMatePalette.surface

        /// Second elevation layer — used for input fields, elevated cards, chat bubbles.
        static let surface2 = HeyMatePalette.field

        /// Third elevation layer — used for hover backgrounds on interactive elements.
        static let surface3 = Color(hex: "#2C2C2C")

        /// Fourth elevation layer — used for active/pressed states on interactive elements.
        static let surface4 = Color(hex: "#373737")

        // ── Paper (notch Today cards) ────────────────────────────────
        // Warm cream paper cards that sit on the notch's black home (the
        // user's pick, 2026-12-02). The accent stays the single color on them.

        /// Paper card fill.
        static let paper = Color(hex: "#F5F0E4")

        /// The header strip along the top of a paper card.
        static let paperStrip = Color(hex: "#EBE4D3")

        /// A second sheet in a paper stack, slightly darker than the top one.
        static let paperShade = Color(hex: "#E0D8C4")

        /// Hairline outline and dot texture on paper.
        static let paperRule = Color.black.opacity(0.08)
        /// Yellow lined notepad for plans: the one warm surface, chosen by the user.
        static let notepad = Color(hex: "#FBF1C4")
        static let notepadEdge = Color(hex: "#EFE0A0")
        static let notepadRule = Color(hex: "#9DB5D6").opacity(0.55)
        static let notepadMargin = Color(hex: "#E59A8C").opacity(0.7)

        /// Notes and cards in the notch: yellow waits on the person, mint is
        /// HeyMate at work.
        static let needsYou = Color(hex: "#F7D65A")
        static let needsYouInk = Color(hex: "#4A3F0E")
        static let atWork = Color(hex: "#CADDD0")
        static let atWorkInk = Color(hex: "#36453B")

        /// Primary ink on paper.
        static let paperInk = Color(hex: "#151515")

        /// Secondary ink on paper.
        static let paperInkSecondary = Color(hex: "#6A6A6E")

        /// The notch home's own black, true neutral to match the hardware notch.
        static let notchBlack = Color.black

        /// Dot grid on the notch home's black.
        static let notchDot = Color.white.opacity(0.07)

        // ── Borders ──────────────────────────────────────────────────

        /// Subtle border — used for card outlines, dividers, input field borders.
        static let borderSubtle = HeyMatePalette.border

        /// Strong border — used for focused inputs, hovered card outlines.
        static let borderStrong = Color(hex: "#3E3E42")

        // ── Text ─────────────────────────────────────────────────────

        /// Primary text — main body text, titles, headings.
        static let textPrimary = HeyMatePalette.primary

        /// Secondary text — descriptions, hints, muted labels.
        static let textSecondary = HeyMatePalette.secondary

        /// Tertiary text — very muted, used for section labels, timestamps, disabled text.
        static let textTertiary = HeyMatePalette.tertiary

        /// Text used on top of the accent fill, like the primary button label.
        static let textOnAccent: Color = .white

        // ── Accent (the buddy's color) ─────────────────────────────
        // The primary fill follows the onboarding theme color so the
        // notch, cursor, and buttons are all recognizably the same buddy.

        /// Accent fill — used for solid button backgrounds. Follows the
        /// onboarding theme color so the notch, cursor, and buttons match.
        static var accent: Color { AppTheme.color }

        /// Accent hover — slightly darker mix of the theme color.
        static var accentHover: Color { AppTheme.color.blendedWithBlack(fraction: 0.18) }

        /// Accent text — brighter mix for labels on dark surfaces.
        static var accentText: Color { AppTheme.color.blendedWithWhite(fraction: 0.28) }

        /// Very subtle accent tint — used for selected item backgrounds.
        static var accentSubtle: Color { AppTheme.color.opacity(0.10) }

        /// The buddy's soft ambient glow — used for hero washes, the
        /// composer focus ring, and the buddy mark's halo.
        static var accentGlow: Color { AppTheme.color.opacity(0.35) }

        // ── Warmth (decorative only) ────────────────────────────────
        // Nebula lilac, paired with the accent in the buddy's glow.
        // Never a status color, never text. If it is communicating state,
        // it is being misused.

        static let warmth = Color(hex: "#B9A9E8")

        /// Soft variant for gradient ends.
        static let warmthSoft = Color(hex: "#B9A9E8").opacity(0.55)

        /// The app icon's indigo halo. Brand identity only — never UI state.
        static let brandGlow = Color(hex: "#5E54FF")

        // ── Semantic Colors ──────────────────────────────────────────

        /// Destructive/error actions — delete buttons, error messages, close button hover.
        static let destructive = HeyMatePalette.destructive        // Radix Red 9

        /// Destructive hover state.
        static let destructiveHover = Color(hex: "#F2555A")   // Radix Red 10

        /// Destructive used for text on dark backgrounds (brighter for readability).
        static let destructiveText = HeyMatePalette.destructiveText    // Radix Red 11

        /// Success — checkmarks, granted status, completion indicators.
        /// Independent green so success states are visually distinct from the accent.
        static let success = Color(hex: "#34D399")      // Tailwind Emerald 400

        /// Warning — caution messages, manual verification failure explanations.
        static let warning = Color(hex: "#FFB224")            // Radix Amber 9

        /// Warning text — brighter variant for text on dark backgrounds.
        static let warningText = Color(hex: "#F1A10D")        // Radix Amber 11

        /// Info/feature highlight — used for prompt card headers, code highlights.
        /// Lighter than accentText so informational elements are visually distinct
        /// from interactive accent-colored elements.
        static let info = Color(hex: "#70B8FF")               // Radix Blue 9

        /// Inline code text color — slightly brighter blue for monospace code snippets.
        static let codeText = Color(hex: "#9DC2FF")           // Radix Blue 11 variant

        // ── Overlay Cursor ───────────────────────────────────────────

        /// The cursor/bubble color used in OverlayWindow — same as the
        /// onboarding theme so the buddy matches the notch rim.
        static var overlayCursorBlue: Color { AppTheme.color }

        // ── Floating Button Gradient ─────────────────────────────────

        /// The floating session button gradient colors (unchanged from original —
        /// this gradient is intentionally distinct from the rest of the palette
        /// to make the floating button stand out as a "jewel" on the desktop).
        static let floatingGradientPurple = Color(hex: "#8F46EB")
        static let floatingGradientPink = Color(hex: "#E84D9E")
        static let floatingGradientOrange = Color(hex: "#FF8C33")

        // ── Chat Bubbles ───────────────────────────────────────────

        /// User message bubble background: a deep blend of the buddy's
        /// color, so the bubble is themed while white text stays readable
        /// across every swatch (a raw Mint or Amber fill would fail).
        static var helpChatUserBubble: Color {
            AppTheme.color.blendedWithBlack(fraction: 0.34)
        }

        /// Slightly lighter variant for hover/pressed states on user bubbles.
        static var helpChatUserBubbleHover: Color {
            AppTheme.color.blendedWithBlack(fraction: 0.22)
        }

        /// Footer/backdrop behind the chat surface.
        static let helpChatBackdrop = Color(hex: "#000000")

        /// Text and icons on a disabled control.
        static var disabledText: Color {
            textPrimary.opacity(0.38)
        }

        // ── Hairlines ────────────────────────────────────────────────

        /// Dividers between bars and sections. Quieter than
        /// `borderSubtle`, which outlines things you can click.
        static var hairline: Color { borderSubtle.opacity(0.6) }

        // ── Notch ────────────────────────────────────────────────────
        // The notch is always bezel black (forced dark), so its controls
        // float on it with no tiles or outlines: white at low opacity is
        // the only fill, and only when hovered, pressed or selected.

        /// A notch control under the pointer.
        static let notchHoverFill = Color.white.opacity(0.08)
        /// A notch control being pressed.
        static let notchPressedFill = Color.white.opacity(0.13)
        /// The selected tab, or a control that is "on".
        static let notchSelectedFill = Color.white.opacity(0.10)
        /// A soft well for something you type into or read (the ask box,
        /// a job card, a live chip). Never stroked.
        static let notchWellFill = Color.white.opacity(0.06)

        // ── Controls ─────────────────────────────────────────────────
        // Matte, not tinted: an "on" switch is ink on paper — black in
        // light mode, white in dark — so settings read calm and the
        // buddy's accent stays reserved for the one action that matters.

        /// Switch track when on.
        static var switchTrackOn: Color { accent }

        /// Switch track when off.
        static var switchTrackOff: Color { surface4 }

        /// Switch knob sitting on the "on" track.
        static var switchKnobOn: Color { .white }

        /// Switch knob sitting on the "off" track.
        static let switchKnobOff = Color(hex: "#B3B3BA")

        /// The selected item in a rail or a segmented control.
        static var selectionFill: Color { surface3 }

        /// Keyboard focus ring on custom controls.
        static var focusRing: Color { textPrimary.opacity(0.55) }

        /// The brief wash on a settings row that search just jumped to.
        static var revealHighlight: Color { textPrimary.opacity(0.06) }

        /// Under a settings card. Barely there in light mode; dark mode
        /// relies on the lighter card fill instead.
        static let cardShadow = Color(hex: "#000000").opacity(0.045)

        /// Laid over frosted chrome (the settings rail, the condensed title
        /// bar) so the blur stays matte and on-palette instead of picking up
        /// the colors behind it.
        static var chromeTint: Color { surface1.opacity(0.55) }
        static var condensedBarTint: Color { background.opacity(0.6) }

        // ── Status ───────────────────────────────────────────────────
        // One mapping per kind of state. Every dot, pill, and label that
        // reports status reads from here, so "listening" is the same color
        // on the notch pill, the header, and the app icon badge.

        /// The buddy's voice state, matching the notch pill: green at rest,
        /// the buddy's own color while it hears or speaks, amber while it
        /// works. Listening is deliberately *not* amber — macOS already
        /// draws its orange mic dot right beside the notch.
        static func voiceStatus(_ state: CompanionVoiceState) -> Color {
            switch state {
            case .idle: return success
            case .listening, .responding: return accent
            case .processing: return warning
            }
        }

        /// An agent run's lifecycle. Waiting on you is amber, broken is red.
        static func agentStatus(_ status: AgentRunStatus) -> Color {
            switch status {
            case .queued, .cancelled: return textTertiary
            case .planning, .running: return accentText
            case .awaitingPlanApproval, .waitingForApproval: return warningText
            case .succeeded: return success
            case .failed: return destructiveText
            }
        }
    }

    // MARK: - Typography
    //
    // Native system text matches the compact macOS controls without
    // leaning playful or editorial. Monospaced technical content stays
    // native. A view should almost never set a raw font outside this scale.

    enum Fonts {
        /// Large page titles (desktop pages).
        static let pageTitle = Font.system(size: 25).weight(.semibold)

        /// Card titles and hero status lines.
        static let title = Font.system(size: 15).weight(.semibold)

        /// Smaller title for compact surfaces (notch card titles).
        static let titleCompact = Font.system(size: 13).weight(.semibold)

        /// Sentence-case section labels. Replaces tracked-out ALL-CAPS
        /// micro headers: warmer, and easier to read at a glance.
        static let sectionLabel = Font.system(size: 11).weight(.semibold)

        /// Emphasized content: row titles, bubble names.
        static let headline = Font.system(size: 13).weight(.semibold)

        /// Default content text.
        static let body = Font.system(size: 12)

        /// Roomier content text: composers, notes, settings rows.
        static let bodyLarge = Font.system(size: 13)

        /// Conversation text — chat bubbles and the message composer,
        /// where people read whole paragraphs.
        static let reading = Font.system(size: 15)

        /// The one big line on an empty state or a mate's home.
        static let hero = Font.system(size: 20).weight(.semibold)

        /// Supporting text: subtitles, hints, timestamps.
        static let caption = Font.system(size: 11)

        /// The floor. Badge counts, keycaps, tiny metadata. Never body copy.
        static let micro = Font.system(size: 10).weight(.medium)

        /// Status words the buddy reports ("Listening", "Ready").
        static let statusWord = Font.system(size: 11).weight(.semibold)

        /// Every capsule control label — buttons, chips, tabs, the status
        /// pill. One size so notch and window controls read as one family.
        static let control = Font.system(size: 12).weight(.semibold)

        /// Window-scale button labels (`DSPrimaryButtonStyle` and friends).
        static let controlLarge = Font.system(size: 13).weight(.semibold)

        /// Keycaps, badges, and tags that must stay legible at the floor.
        static let keycap = Font.system(size: 10).weight(.semibold)

        /// Numbers that tick — timers, elapsed time, counters. Tabular so
        /// the digits don't jitter.
        static let numeric = Font.system(size: 11, weight: .medium).monospacedDigit()

        /// Code blocks in chat replies. Monospaced so indentation lines up.
        static let code = Font.system(size: 13, design: .monospaced)

        /// Large tabular numbers — the timer face, battery percentage.
        static let numericLarge = Font.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit()

        /// Identifiers a person may need to copy exactly — bundle ids,
        /// addresses, file paths.
        static let mono = Font.system(size: 12, design: .monospaced)

        /// Long-form editing — the behavior contract and other text files
        /// edited in place.
        static let editor = Font.system(size: 14)
    }

    // MARK: - Glyphs
    //
    // SF Symbols stay on SF so their optical weight matches macOS. Four
    // sizes cover every icon in the app; pick by role, not by eye.

    enum Glyph {
        /// Inline marks inside a label (the mic in a hint, the stop square).
        static let micro = Font.system(size: 9, weight: .bold)
        /// Chevrons, row accessories, icons beside caption text.
        static let small = Font.system(size: 11, weight: .semibold)
        /// Icon buttons and toolbar actions — the default.
        static let regular = Font.system(size: 13, weight: .medium)
        /// Tile and door icons.
        static let large = Font.system(size: 15, weight: .medium)
    }

    // MARK: - Control Metrics
    //
    // Heights from the macOS HIG. Every clickable thing in the notch and
    // the window lands on one of these, so rows line up across surfaces.

    enum ControlSize {
        /// Inline link-style actions.
        static let small: CGFloat = 24
        /// Icon buttons, capsule buttons, chips. The default.
        static let regular: CGFloat = 28
        /// Window-scale buttons and hero composers.
        static let large: CGFloat = 32
    }

    // MARK: - Settings Metrics
    //
    // One unhurried rhythm for every settings page: an 18pt row inset, a
    // 52pt row floor, 36pt between sections, and a narrow reading column,
    // so a page reads as a few calm groups rather than a dense form.
    // Trailing controls share widths so their edges line up down a page.

    enum SettingsLayout {
        /// The section rail beside the settings content.
        static let railWidth: CGFloat = 224
        /// Reading measure of the settings column.
        static let contentMaxWidth: CGFloat = 640
        /// Page gutters.
        static let pageHorizontalPadding: CGFloat = 40
        static let pageVerticalPadding: CGFloat = 40
        /// Gap between sections on a page.
        static let sectionSpacing: CGFloat = 36
        /// Gap between a section's header, card, and footer.
        static let sectionInnerSpacing: CGFloat = 10
        /// Row insets inside a section card.
        static let rowHorizontalPadding: CGFloat = 18
        static let rowVerticalPadding: CGFloat = 14
        /// The shortest a row may be.
        static let rowMinHeight: CGFloat = 52
        /// Leading icon column, so titles align whether or not a row has one.
        static let rowIconWidth: CGFloat = 20
        /// Gap between a row's text and its trailing control.
        static let rowAccessorySpacing: CGFloat = 20
        /// Trailing menu pickers.
        static let pickerWidth: CGFloat = 210
        /// Trailing segmented controls.
        static let segmentedWidth: CGFloat = 200
        /// Text and secure fields in a row.
        static let fieldMinWidth: CGFloat = 240
        /// The switch control.
        static let switchWidth: CGFloat = 32
        static let switchHeight: CGFloat = 18
        static let switchKnobInset: CGFloat = 2
        /// Accent swatches.
        static let swatchSide: CGFloat = 22
        /// The radio circle on a pick-one row.
        static let radioSide: CGFloat = 16
        /// How long a row stays highlighted after search jumps to it.
        static let revealHighlightSeconds: Double = 1.6
        /// Section cards: pebble corners, a hairline, and a shadow soft
        /// enough to lift the card without drawing a box around it.
        static let cardCornerRadius: CGFloat = DS.CornerRadius.extraLarge
        static let cardShadowRadius: CGFloat = 18
        static let cardShadowY: CGFloat = 6
        /// Rail items.
        static let railItemHeight: CGFloat = 32
        /// How far a page scrolls before its title condenses into the
        /// frosted bar at the top.
        static let condensedTitleThreshold: CGFloat = 56
        static let condensedTitleBarHeight: CGFloat = 40
    }

    // MARK: - Spacing (for reference, not enforced)

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }

    // MARK: - Corner Radii
    //
    // Friendlier means rounder. Corners lean generous and always use
    // `.continuous` so surfaces feel like pebbles, not boxes.

    enum CornerRadius {
        /// Small elements like tags, badges, and icon wells.
        static let small: CGFloat = 8
        /// Input fields, inset wells inside a card.
        static let medium: CGFloat = 10
        /// Rows and tiles — anything that sits in a list or grid.
        static let large: CGFloat = 12
        /// Cards — composer cards, agent cards, callouts.
        static let extraLarge: CGFloat = 16
        /// Hero surfaces (the buddy card, the composer).
        static let hero: CGFloat = 20
    }

    // MARK: - Animation Durations

    enum Animation {
        /// Quick state changes — hover in/out, press feedback.
        static let fast: Double = 0.15
        /// Standard transitions — content reveal, button state changes.
        static let normal: Double = 0.25

        /// The buddy's default settle — a gentle spring with a hint of
        /// bounce. Used for state changes that should feel alive rather
        /// than mechanical.
        static let buddySpring = SwiftUI.Animation.spring(response: 0.42, dampingFraction: 0.78)

        /// Snappier spring for small controls (chips, dots, toggles).
        static let controlSpring = SwiftUI.Animation.spring(response: 0.28, dampingFraction: 0.72)

        /// Moving between settings pages and sliding the rail selection.
        /// Critically damped, so nothing overshoots in a settings window.
        static let settingsPage = SwiftUI.Animation.spring(response: 0.36, dampingFraction: 0.9)

        /// Expanding and collapsing a disclosure inside a settings card.
        static let settingsDisclosure = SwiftUI.Animation.spring(response: 0.32, dampingFraction: 0.88)

        /// What settings motion becomes under Reduce Motion: a plain fade,
        /// with nothing sliding or lifting.
        static let reducedMotionFade = SwiftUI.Animation.easeInOut(duration: fast)
    }
}

// MARK: - The Buddy Mark (signature component)

/// The buddy itself, as a UI element: a soft squircle in the theme color's
/// tint with the cursor-rays glyph and an optional live state dot. Used
/// wherever the buddy is "present" — the sidebar header, the notch hero,
/// empty states, assistant chat bubbles. One character, one look, so the
/// app never feels like a patchwork of unrelated panels.
///
/// The breathing halo is a `repeatForever` implicit animation while the
/// buddy is active, which Core Animation runs on the render server — no
/// SwiftUI body re-evaluation, matching the pill's idle-cost rules.
struct BuddyMark: View {
    enum Size {
        case small, standard, hero

        var side: CGFloat {
            switch self {
            case .small: return 22
            case .standard: return 34
            case .hero: return 56
            }
        }

        var glyphSize: CGFloat { side * 0.42 }

        var cornerRadius: CGFloat { side * 0.30 }

        var dotSide: CGFloat { side * 0.26 }
    }

    /// What the buddy is doing. Drives the dot color; nil hides the dot.
    var state: CompanionVoiceState? = nil

    var color: Color = DS.Colors.accent

    @State private var isBreathingIn = false
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    init(size: Size = .standard, state: CompanionVoiceState? = nil, color: Color = DS.Colors.accent) {
        self.size = size
        self.state = state
        self.color = color
    }

    let size: Size

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                .fill(color.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                        .stroke(color.opacity(0.28), lineWidth: 1)
                )
                .shadow(
                    color: color.opacity(isBreathingIn ? 0.45 : 0.22),
                    radius: isBreathingIn ? 10 : 5
                )

            Image(systemName: "cursorarrow.rays")
                .font(.system(size: size.glyphSize, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size.side, height: size.side)
        .overlay(alignment: .bottomTrailing) {
            if let state {
                Circle()
                    .fill(dotColor(for: state))
                    .frame(width: size.dotSide, height: size.dotSide)
                    .overlay(Circle().stroke(DS.Colors.background, lineWidth: size.side * 0.06))
                    .shadow(color: dotColor(for: state).opacity(0.7), radius: 3)
                    .offset(x: size.side * 0.05, y: size.side * 0.05)
            }
        }
        .onAppear {
            // Breathing is only for a *live* buddy (a state dot is showing).
            // Static marks — chat avatars, empty-state heroes — stay still,
            // so a transcript full of them doesn't thrum.
            guard state != nil, !accessibilityReduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                isBreathingIn = true
            }
        }
        .accessibilityHidden(true)
    }

    private func dotColor(for state: CompanionVoiceState) -> Color {
        DS.Colors.voiceStatus(state)
    }
}

// MARK: - Status Dot

/// The glowing dot every status readout uses — voice state, agent state,
/// connection state. One size and one glow so a row of them lines up.
struct DSStatusDot: View {
    let color: Color
    var size: CGFloat = 6

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: color.opacity(0.6), radius: 3)
            .accessibilityHidden(true)
    }
}

// MARK: - Section Label

/// The friendly section header: sentence case, rounded, muted. Replaces
/// tracked-out ALL-CAPS micro text, which read as stern and generic.
struct DSSectionLabel: View {
    let title: String
    var accessory: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(DS.Fonts.sectionLabel)
                .foregroundColor(DS.Colors.textSecondary)
            if let accessory {
                Text(accessory)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
    }
}

// MARK: - Card Surfaces

extension View {
    /// The standard warm card: `surface1` fill, subtle border, generous
    /// continuous corners. Desktop pages and notch content share it so the
    /// two surfaces cannot drift apart visually.
    func dsCard(cornerRadius: CGFloat = DS.CornerRadius.extraLarge) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 1)
            )
    }

    /// Translucent surfaces for content that floats over the nebula (the
    /// notch card, the Mate home). Four roles replace the dozen one-off
    /// fill-opacity / radius / stroke combinations the views used to pick
    /// by hand.
    func dsSurface(
        _ surface: DSSurface,
        cornerRadius: CGFloat? = nil,
        isHighlighted: Bool = false
    ) -> some View {
        let radius = cornerRadius ?? surface.defaultCornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background(shape.fill(surface.fill(isHighlighted: isHighlighted)))
            .overlay(
                shape.stroke(
                    surface.stroke(isHighlighted: isHighlighted),
                    lineWidth: surface.strokeWidth
                )
            )
            .contentShape(shape)
    }
}

/// Roles for `dsSurface`. Pick by what the thing *is*, not how dark it
/// should look.
enum DSSurface {
    /// A content card: composer, agent job, form group.
    case card
    /// A clickable row or tile. Lifts when highlighted (hovered).
    case row
    /// A recessed well inside a card: plan preview, code, empty slot.
    case inset
    /// A callout tinted by meaning — warning, suggestion, the buddy's hero.
    case tinted(Color)

    var defaultCornerRadius: CGFloat {
        switch self {
        case .card, .tinted: return DS.CornerRadius.extraLarge
        case .row: return DS.CornerRadius.large
        case .inset: return DS.CornerRadius.medium
        }
    }

    func fill(isHighlighted: Bool) -> Color {
        switch self {
        case .card: return DS.Colors.surface2.opacity(0.72)
        case .row: return DS.Colors.surface2.opacity(isHighlighted ? 0.9 : 0.62)
        case .inset: return DS.Colors.surface3.opacity(0.5)
        case .tinted(let tint): return tint.opacity(isHighlighted ? 0.14 : 0.09)
        }
    }

    func stroke(isHighlighted: Bool) -> Color {
        switch self {
        case .card: return DS.Colors.borderSubtle
        case .row: return isHighlighted ? DS.Colors.borderStrong : DS.Colors.borderSubtle
        case .inset: return .clear
        case .tinted(let tint): return tint.opacity(isHighlighted ? 0.42 : 0.28)
        }
    }

    var strokeWidth: CGFloat {
        switch self {
        case .card, .row: return 0.5
        case .inset: return 0
        case .tinted: return 0.7
        }
    }
}

// MARK: - Capsule Buttons

/// The compact capsule button for dense surfaces — the notch, cards, row
/// actions. Replaces the half-dozen hand-rolled `Text().background(Capsule())`
/// buttons that each picked their own font, padding, and fill.
struct DSCapsuleButtonStyle: ButtonStyle {
    enum Role {
        /// The one action a card is asking for. Accent fill.
        case primary
        /// Supporting action. Neutral fill.
        case secondary
        /// Low-emphasis action. No fill until hovered.
        case quiet
        /// Destroys something. Red tint.
        case destructive
        /// Supporting action on a paper card. White fill, dark ink.
        case paper
        /// Low-emphasis action on a paper card.
        case paperQuiet
    }

    var role: Role = .secondary
    var height: CGFloat = DS.ControlSize.regular

    func makeBody(configuration: Configuration) -> some View {
        DSCapsuleButtonBody(configuration: configuration, requestedRole: role, height: height)
    }
}

private struct DSCapsuleButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let requestedRole: DSCapsuleButtonStyle.Role
    let height: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dsInk) private var ink
    @State private var isHovered = false

    /// On paper, the dark neutral roles turn into their paper versions.
    private var role: DSCapsuleButtonStyle.Role {
        guard ink.isPaper else { return requestedRole }
        switch requestedRole {
        case .secondary: return .paper
        case .quiet: return .paperQuiet
        default: return requestedRole
        }
    }

    var body: some View {
        configuration.label
            .font(DS.Fonts.control)
            .lineLimit(1)
            .foregroundColor(foreground)
            .padding(.horizontal, height >= DS.ControlSize.regular ? 12 : 9)
            .frame(minHeight: height)
            .background {
                if role == .primary && isEnabled {
                    DSGlassSurface(cornerRadius: height / 2, isPressed: configuration.isPressed, isHovered: isHovered)
                } else if role == .primary {
                    // Disabled: a plain neutral pill, not washed-out blue glass.
                    Capsule(style: .continuous).fill(DS.Colors.surface3)
                } else {
                    Capsule(style: .continuous).fill(background)
                        .overlay {
                            if role == .paper {
                                Capsule(style: .continuous).strokeBorder(DS.Colors.paperRule)
                            }
                        }
                }
            }
            .contentShape(Capsule())
            .opacity(isEnabled || role == .primary ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: DS.Animation.fast), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: DS.Animation.fast), value: isHovered)
            .onHover { isHovered = $0 && isEnabled }
            .pointerCursor(isEnabled: isEnabled)
    }

    private var foreground: Color {
        switch role {
        case .primary: return isEnabled ? DS.Colors.glassInk : DS.Colors.textTertiary
        case .secondary: return DS.Colors.textPrimary.opacity(0.9)
        case .quiet: return isHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary
        case .destructive: return DS.Colors.destructiveText
        case .paper: return DS.Colors.paperInk
        case .paperQuiet: return isHovered ? DS.Colors.paperInk : DS.Colors.paperInkSecondary
        }
    }

    private var background: Color {
        let isActive = isHovered || configuration.isPressed
        switch role {
        case .primary: return isActive ? DS.Colors.accentHover : DS.Colors.accent
        case .secondary: return isActive ? DS.Colors.surface4 : DS.Colors.surface3
        case .quiet: return isActive ? DS.Colors.surface3.opacity(0.7) : .clear
        case .destructive: return DS.Colors.destructive.opacity(isActive ? 0.24 : 0.12)
        case .paper: return isActive ? DS.Colors.paperStrip : .white
        case .paperQuiet: return isActive ? DS.Colors.paperRule : .clear
        }
    }
}

extension View {
    /// Applies the compact capsule button style. See `DSCapsuleButtonStyle`.
    func dsCapsuleButtonStyle(
        _ role: DSCapsuleButtonStyle.Role = .secondary,
        height: CGFloat = DS.ControlSize.regular
    ) -> some View {
        self.buttonStyle(DSCapsuleButtonStyle(role: role, height: height))
    }
}

// MARK: - Buttons
//
// The capsule buttons share one body and differ only in colour. Hover and
// press state live in that view rather than in the style, and the pointing
// hand comes from AppKit cursor rects, which stay balanced when a button
// disappears while hovered (NSCursor push and pop do not).

private enum DSButtonPhase {
    case rest, hovered, pressed
}

private enum DSCapsuleVariant {
    /// The one main action on a screen: accent fill, a glow that breathes
    /// while hovered.
    case primary
    /// A supporting action on a neutral surface.
    case secondary
    /// A quiet action that only shows a fill on hover.
    case tertiary
    /// Something that can't be undone: red tint, white text on hover.
    case destructive

    var horizontalPadding: CGFloat {
        switch self {
        case .primary: return 16
        case .secondary, .destructive: return 14
        case .tertiary: return 12
        }
    }

    func fill(_ phase: DSButtonPhase) -> Color {
        switch (self, phase) {
        case (.primary, .rest): return DS.Colors.accent
        case (.primary, .hovered): return DS.Colors.accentHover
        case (.primary, .pressed): return DS.Colors.accentHover.blendedWithWhite(fraction: 0.12)
        case (.secondary, .rest): return DS.Colors.surface2
        case (.secondary, .hovered): return DS.Colors.surface3
        case (.secondary, .pressed): return DS.Colors.surface4
        case (.tertiary, .rest): return .clear
        case (.tertiary, .hovered): return DS.Colors.surface2
        case (.tertiary, .pressed): return DS.Colors.surface3
        case (.destructive, .rest): return DS.Colors.destructive.opacity(0.10)
        case (.destructive, .hovered): return DS.Colors.destructive.opacity(0.30)
        case (.destructive, .pressed): return DS.Colors.destructive.opacity(0.40)
        }
    }

    func stroke(_ phase: DSButtonPhase) -> Color? {
        guard self == .destructive else { return nil }
        return DS.Colors.destructive.opacity(phase == .rest ? 0.15 : 0.40)
    }

    func foreground(_ phase: DSButtonPhase) -> Color {
        switch (self, phase) {
        case (.primary, _): return DS.Colors.glassInk
        case (.secondary, _): return DS.Colors.textPrimary
        case (.tertiary, .rest): return DS.Colors.textSecondary
        case (.tertiary, .hovered): return DS.Colors.accentText
        case (.tertiary, .pressed): return DS.Colors.accentHover
        case (.destructive, .rest): return DS.Colors.destructiveText
        case (.destructive, _): return .white
        }
    }
}

private struct DSCapsuleButton: View {
    let configuration: ButtonStyle.Configuration
    let variant: DSCapsuleVariant
    let isFullWidth: Bool

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var phase: DSButtonPhase {
        configuration.isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    var body: some View {
        configuration.label
            .font(DS.Fonts.controlLarge)
            .foregroundColor(variant.foreground(phase))
            .frame(maxWidth: isFullWidth ? .infinity : nil)
            .padding(.horizontal, isFullWidth ? 0 : variant.horizontalPadding)
            .frame(minHeight: DS.ControlSize.large)
            .background {
                if variant == .primary {
                    DSGlassSurface(cornerRadius: DS.ControlSize.large / 2, isPressed: configuration.isPressed, isHovered: isHovered)
                } else {
                    Capsule().fill(variant.fill(phase))
                }
            }
            .overlay {
                if let stroke = variant.stroke(phase) {
                    Capsule().stroke(stroke, lineWidth: 1)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
            .onHover(perform: hoverChanged)
            .pointerCursor()
    }

    private func hoverChanged(_ hovering: Bool) {
        isHovered = hovering && isEnabled
    }
}

/// The main call to action; at most one per view.
struct DSPrimaryButtonStyle: ButtonStyle {
    var isFullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        DSCapsuleButton(configuration: configuration, variant: .primary, isFullWidth: isFullWidth)
    }
}

/// A supporting action with less weight than the primary one.
struct DSSecondaryButtonStyle: ButtonStyle {
    var isFullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        DSCapsuleButton(configuration: configuration, variant: .secondary, isFullWidth: isFullWidth)
    }
}

/// A low-emphasis action: navigation links, sidebar items.
struct DSTertiaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DSCapsuleButton(configuration: configuration, variant: .tertiary, isFullWidth: false)
    }
}

/// An action that can't be undone, such as deleting.
struct DSDestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DSCapsuleButton(configuration: configuration, variant: .destructive, isFullWidth: false)
    }
}

/// A borderless icon button for toolbars and message actions: no chrome at
/// rest, a soft fill on hover, and the whole square clickable rather than
/// just the glyph's pixels. `isActive` keeps the fill on for toggles.
struct DSToolbarIconButtonStyle: ButtonStyle {
    var size: CGFloat = DS.ControlSize.regular
    var isActive = false
    /// Fill for the active state when it should read as "on" (a mode, a
    /// live mic) rather than merely selected. Glyph turns `textOnAccent`.
    var activeFill: Color?
    var isDestructiveOnHover = false
    /// Sits on a light `DSGlassSurface` (a selected row): ink glyphs and
    /// ink-tinted hover fill instead of theme surfaces.
    var onGlass = false

    func makeBody(configuration: Configuration) -> some View {
        DSToolbarIconButton(
            configuration: configuration,
            size: size,
            isActive: isActive,
            activeFill: activeFill,
            isDestructiveOnHover: isDestructiveOnHover,
            onGlass: onGlass
        )
    }
}

private struct DSToolbarIconButton: View {
    let configuration: ButtonStyle.Configuration
    let size: CGFloat
    let isActive: Bool
    let activeFill: Color?
    let isDestructiveOnHover: Bool
    let onGlass: Bool

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
        configuration.label
            .foregroundColor(foreground)
            .frame(width: size, height: size)
            .background(shape.fill(fill))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovered = $0 && isEnabled }
            .pointerCursor(isEnabled: isEnabled)
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }

    private var fill: Color {
        if isActive, let activeFill { return activeFill.opacity(configuration.isPressed ? 0.85 : 1) }
        if onGlass {
            if configuration.isPressed || isActive { return DS.Colors.glassInk.opacity(0.16) }
            return isHovered ? DS.Colors.glassInk.opacity(0.10) : .clear
        }
        if configuration.isPressed || isActive { return DS.Colors.surface3 }
        return isHovered ? DS.Colors.surface2 : .clear
    }

    private var foreground: Color {
        if isActive && activeFill != nil { return DS.Colors.textOnAccent }
        if isHovered && isDestructiveOnHover { return DS.Colors.destructiveText }
        if onGlass { return DS.Colors.glassInk.opacity(isHovered || isActive ? 1 : 0.68) }
        return isHovered || isActive ? DS.Colors.textPrimary : DS.Colors.textSecondary
    }
}

/// A small round icon button with an optional tooltip that appears after
/// a short hover, the way native tooltips do.
private struct DSRoundIconButton: View {
    let configuration: ButtonStyle.Configuration
    let size: CGFloat
    let isDestructiveOnHover: Bool
    let tooltip: String?
    /// Where the tooltip sits horizontally: `.leading` near a window's left
    /// edge (it extends right), `.trailing` near the right edge.
    let tooltipAlignment: Alignment

    @State private var isHovered = false
    @State private var showsTooltip = false

    private var phase: DSButtonPhase {
        configuration.isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    private var warns: Bool { isDestructiveOnHover && phase != .rest }

    var body: some View {
        configuration.label
            .font(.system(size: size * 0.43, weight: .semibold))
            .foregroundColor(warns ? .white : phase == .rest ? DS.Colors.textSecondary : DS.Colors.textPrimary)
            .frame(width: size, height: size)
            .background(Circle().fill(fill))
            .overlay(Circle().stroke(stroke, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: DS.Animation.fast), value: configuration.isPressed)
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
            .contentShape(Circle())
            .pointerCursor()
            .onHover { isHovered = $0 }
            // Restarted on every hover change: show after 0.6 s of hovering,
            // hide at once when the pointer leaves.
            .task(id: isHovered) {
                guard isHovered else {
                    withAnimation(.easeOut(duration: 0.1)) { showsTooltip = false }
                    return
                }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.15)) { showsTooltip = true }
            }
            .overlay(alignment: tooltipAlignment) {
                if showsTooltip, let tooltip, !tooltip.isEmpty {
                    DSTooltipBubble(text: tooltip)
                        .offset(y: -(size / 2 + 20))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
    }

    private var fill: Color {
        switch (isDestructiveOnHover, phase) {
        case (true, .pressed): return DS.Colors.destructive.opacity(0.40)
        case (true, .hovered): return DS.Colors.destructive.opacity(0.30)
        case (_, .pressed): return DS.Colors.surface4
        case (_, .hovered): return DS.Colors.surface3
        case (_, .rest): return DS.Colors.surface2
        }
    }

    private var stroke: Color {
        if warns { return DS.Colors.destructive.opacity(0.30) }
        return phase == .rest ? DS.Colors.borderSubtle.opacity(0.5) : DS.Colors.borderStrong
    }
}

/// A frosted label with a faint top highlight and a soft drop shadow.
private struct DSTooltipBubble: View {
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        Text(text)
            .font(DS.Fonts.caption.weight(.medium))
            .foregroundColor(DS.Colors.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(shape.fill(DS.Colors.surface3.opacity(0.85)))
            .overlay {
                shape.stroke(Color.white.opacity(0.20), lineWidth: 0.8)
                shape.trim(from: 0, to: 0.5).stroke(
                    LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.8
                )
            }
            .shadow(color: .black.opacity(0.42), radius: 14, y: 8)
            .shadow(color: .black.opacity(0.26), radius: 4, y: 2)
            .fixedSize()
    }
}

private struct DSRoundIconButtonStyle: ButtonStyle {
    let size: CGFloat
    let isDestructiveOnHover: Bool
    let tooltip: String?
    let tooltipAlignment: Alignment

    func makeBody(configuration: Configuration) -> some View {
        DSRoundIconButton(
            configuration: configuration,
            size: size,
            isDestructiveOnHover: isDestructiveOnHover,
            tooltip: tooltip,
            tooltipAlignment: tooltipAlignment
        )
    }
}

extension View {
    /// Borderless icon button with a full-size hit area. See `DSToolbarIconButtonStyle`.
    func dsToolbarIconButtonStyle(
        size: CGFloat = DS.ControlSize.regular,
        isActive: Bool = false,
        activeFill: Color? = nil,
        isDestructiveOnHover: Bool = false,
        onGlass: Bool = false
    ) -> some View {
        buttonStyle(DSToolbarIconButtonStyle(
            size: size,
            isActive: isActive,
            activeFill: activeFill,
            isDestructiveOnHover: isDestructiveOnHover,
            onGlass: onGlass
        ))
    }

    /// A compact round icon button, optionally with a tooltip.
    func dsIconButtonStyle(
        size: CGFloat = 28,
        isDestructiveOnHover: Bool = false,
        tooltip: String? = nil,
        tooltipAlignment: Alignment = .center
    ) -> some View {
        buttonStyle(DSRoundIconButtonStyle(
            size: size,
            isDestructiveOnHover: isDestructiveOnHover,
            tooltip: tooltip,
            tooltipAlignment: tooltipAlignment
        ))
    }

    /// Pads a bare glyph label (an `xmark`, a chevron) out to a clickable
    /// square, so a plain-style button isn't only as big as its pixels.
    func dsIconHitArea(_ side: CGFloat = DS.ControlSize.small) -> some View {
        frame(minWidth: side, minHeight: side)
            .contentShape(Rectangle())
    }

    /// Shows the pointing hand over this view. Disabled controls pass
    /// `false` and keep the arrow.
    func pointerCursor(isEnabled: Bool = true) -> some View {
        overlay {
            if isEnabled { PointingHandArea() }
        }
    }
}

/// A transparent AppKit view that claims its bounds for the pointing hand
/// through cursor rects, and lets every click through.
private struct PointingHandArea: NSViewRepresentable {
    final class CursorView: NSView {
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView { CursorView() }

    /// Size changes move the rect, so ask AppKit to recompute it.
    func updateNSView(_ view: NSView, context: Context) {
        view.window?.invalidateCursorRects(for: view)
    }
}

// MARK: - Colour helpers

extension Color {
    /// A colour that follows the appearance of the view it is drawn in,
    /// not just the system setting. The notch panel is always dark while
    /// the desktop window follows the system, and one token serves both.
    init(light: String, dark: String) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let usesDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(Color(hex: usesDark ? dark : light))
        })
    }

    /// "#RRGGBB" or "RRGGBB"; anything unreadable is black.
    init(hex: String) {
        let digits = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        let value = UInt32(digits, radix: 16) ?? 0
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// Moves this colour toward white by `fraction` (0 unchanged, 1 white).
    func blendedWithWhite(fraction: Double) -> Color {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return self }
        func lift(_ component: CGFloat) -> Double { component + (1 - component) * fraction }
        return Color(red: lift(rgb.redComponent), green: lift(rgb.greenComponent), blue: lift(rgb.blueComponent))
    }

    /// Moves this colour toward black by `fraction` (0 unchanged, 1 black).
    func blendedWithBlack(fraction: Double) -> Color {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return self }
        func dim(_ component: CGFloat) -> Double { component * (1 - fraction) }
        return Color(red: dim(rgb.redComponent), green: dim(rgb.greenComponent), blue: dim(rgb.blueComponent))
    }
}

/// Icy glass treatment shared by the real voice control and selected chat rows.
/// The one glossy surface: reserved for a screen's main action. It is
/// built from the picked accent, so it never drifts to another hue.
struct DSGlassSurface: View {
    var cornerRadius: CGFloat = 12
    var isPressed = false
    var isHovered = false

    var body: some View {
        let accent = AppTheme.color
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(LinearGradient(
            stops: [
                .init(color: accent.blendedWithWhite(fraction: 0.93), location: 0),
                .init(color: accent.blendedWithWhite(fraction: 0.78), location: 0.27),
                .init(color: accent.blendedWithWhite(fraction: 0.62), location: 0.62),
                .init(color: accent.blendedWithWhite(fraction: 0.40), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        ))
        .overlay(alignment: .top) {
            Capsule().fill(LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.92), .white.opacity(0.20)], startPoint: .leading, endPoint: .trailing))
                .frame(height: 3).padding(.horizontal, max(12, cornerRadius * 0.7)).padding(.top, 4)
        }
        .overlay(alignment: .bottom) {
            Capsule().fill(accent.blendedWithWhite(fraction: 0.15).opacity(0.55))
                .frame(height: 2).padding(.horizontal, max(10, cornerRadius * 0.65)).padding(.bottom, 2)
        }
        .overlay(shape.strokeBorder(LinearGradient(colors: [accent.blendedWithWhite(fraction: 0.85),
                                                            accent.blendedWithWhite(fraction: 0.45),
                                                            accent.blendedWithWhite(fraction: 0.75)],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1.1))
        .clipShape(shape)
        .brightness(isPressed ? -0.055 : isHovered ? 0.025 : 0)
        .shadow(color: Color.black.opacity(isPressed ? 0.12 : 0.28), radius: isPressed ? 2 : 5, y: isPressed ? 1 : 3)
        .shadow(color: accent.blendedWithWhite(fraction: 0.6).opacity(isHovered && !isPressed ? 0.15 : 0), radius: 9, y: 1)
        .allowsHitTesting(false)
    }
}

// MARK: - Paper
//
// Work a mate makes or asks you to decide sits on paper; conversation stays
// on black. Views that can land on either read their ink from the
// environment, so one component reads correctly on both.

/// The text colors for the surface a view is drawn on.
struct DSInk: Equatable {
    var primary: Color
    var secondary: Color
    var tertiary: Color
    var rule: Color
    var well: Color
    var isPaper: Bool

    static let dark = DSInk(primary: DS.Colors.textPrimary, secondary: DS.Colors.textSecondary,
                            tertiary: DS.Colors.textTertiary, rule: DS.Colors.borderSubtle,
                            well: DS.Colors.surface1, isPaper: false)
    static let paper = DSInk(primary: DS.Colors.paperInk, secondary: DS.Colors.paperInkSecondary,
                             tertiary: DS.Colors.paperInkSecondary.opacity(0.8), rule: DS.Colors.paperRule,
                             well: Color.black.opacity(0.045), isPaper: true)
}

extension EnvironmentValues {
    @Entry var dsInk: DSInk = .dark
    /// Body size for a reply's words. The day window reads bigger.
    @Entry var chatReadingFont: Font = DS.Fonts.reading
}

/// A sheet of matte paper with a faint dot grid.
struct PaperSurface: View {
    var cornerRadius: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(DS.Colors.paper)
            .overlay { NotchDotGrid(color: DS.Colors.paperRule, spacing: 14, radius: 0.8).clipShape(shape) }
            .overlay { shape.strokeBorder(DS.Colors.paperRule) }
            .allowsHitTesting(false)
    }
}

/// The strip across the top of a paper card: status, then quiet details.
struct PaperStrip<Trailing: View>: View {
    var dot: Color? = nil
    let status: String
    var detail: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            if let dot {
                Circle().fill(dot).frame(width: 7, height: 7).accessibilityHidden(true)
            }
            Text(status).fontWeight(.semibold).foregroundStyle(DS.Colors.paperInk)
            if let detail {
                Text(detail).foregroundStyle(DS.Colors.paperInkSecondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            trailing()
        }
        .font(DS.Fonts.caption)
        .monospacedDigit()
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Colors.paperStrip)
    }
}

extension PaperStrip where Trailing == EmptyView {
    init(dot: Color? = nil, status: String, detail: String? = nil) {
        self.init(dot: dot, status: status, detail: detail) { EmptyView() }
    }
}

extension View {
    /// Puts the view on a paper card and switches its ink to paper. `tilt`
    /// is in degrees and drops to zero with Reduce Motion.
    func paperCard(cornerRadius: CGFloat = 16, tilt: Double = 0) -> some View {
        modifier(PaperCardModifier(cornerRadius: cornerRadius, tilt: tilt))
    }
}

private struct PaperCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tilt: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .environment(\.dsInk, .paper)
            .foregroundStyle(DS.Colors.paperInk)
            .background { PaperSurface(cornerRadius: cornerRadius) }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
            .rotationEffect(.degrees(reduceMotion ? 0 : tilt))
    }
}

/// A request to act on your Mac: dark with an amber edge, never paper, so
/// it can't be mistaken for ordinary output.
struct PermissionSurface: View {
    var cornerRadius: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(DS.Colors.surface1)
            .overlay(shape.fill(DS.Colors.warningText.opacity(0.07)))
            .overlay(shape.strokeBorder(DS.Colors.warningText.opacity(0.45), lineWidth: 1))
            .allowsHitTesting(false)
    }
}

/// Your own chat bubble: a flat wash of the accent, so your words read as
/// yours without the gloss reserved for actions.
struct UserBubbleSurface: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
        shape.fill(DS.Colors.accent.opacity(0.22))
            .overlay(shape.strokeBorder(DS.Colors.accent.opacity(0.38), lineWidth: 1))
            .allowsHitTesting(false)
    }
}

/// A selected row, tab or segment: a quiet lit step above its surface.
/// Selection is not an action, so it never uses the accent glass.
struct DSSelectionSurface: View {
    var cornerRadius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(Color.white.opacity(0.10))
            .overlay(shape.strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .allowsHitTesting(false)
    }
}

/// The surface an assistant reply sits on: a quiet step above the
/// background with a hairline edge and a lit top rim, so a reply reads as
/// one bubble without competing with the user's glass bubble.
struct ChatReplySurface: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
        shape.fill(HeyMatePalette.chatReply)
            .overlay(shape.strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.04)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .allowsHitTesting(false)
    }
}

extension View {
    func chatReplyBubble() -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(ChatReplySurface())
    }

    /// A reply drawn as a reel sits on the chat itself, not in a bubble.
    @ViewBuilder
    func chatReplyBubble(unlessReel text: String) -> some View {
        if ChatReplyText.hasReel(text) {
            padding(.vertical, 4)
        } else {
            chatReplyBubble()
        }
    }
}

struct MateSelectionSurface: View {
    var selected: Bool
    var hovered: Bool
    var body: some View {
        Group {
            if selected {
                DSSelectionSurface(cornerRadius: DS.CornerRadius.large)
            } else {
                RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                    .fill(hovered ? DS.Colors.surface2 : Color.clear)
            }
        }.allowsHitTesting(false)
    }
}

extension View {
    /// For surfaces that are black whatever the Mac's appearance: the notch
    /// and everything that drops from it. Pins the dark color scheme so
    /// `.primary`, `.secondary`, materials and system controls inside stay
    /// light-on-dark when the Mac is in light mode. Panel `appearance`
    /// alone does not reliably reach SwiftUI's color scheme.
    func alwaysDarkSurface() -> some View {
        environment(\.colorScheme, .dark)
    }
}
