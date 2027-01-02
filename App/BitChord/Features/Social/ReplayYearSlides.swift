// Renders all 13 animated Replay year story slides matching Android's ReplayYearSlides.kt.

import BitChordCore
import Foundation
import Replay
import SwiftUI
import Theming
import UIKit

private struct ReplayYearCoverImagesKey: EnvironmentKey {
    static let defaultValue: [String: UIImage] = [:]
}

extension EnvironmentValues {
    var replayYearCoverImages: [String: UIImage] {
        get { self[ReplayYearCoverImagesKey.self] }
        set { self[ReplayYearCoverImagesKey.self] = newValue }
    }
}

private struct YearCoverView<S: Shape>: View {
    let url: String?
    let fallbackText: String
    let size: CGFloat
    let shape: S
    var pixels: Int = ArtworkSize.row
    var elevated: Bool = false

    @Environment(\.replayYearCoverImages) private var preloaded

    var body: some View {
        if let url, let image = preloaded[url] {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(shape)
                .shadow(color: .black.opacity(elevated ? 0.35 : 0), radius: elevated ? 12 : 0, y: elevated ? 6 : 0)
                .accessibilityHidden(true)
        } else {
            ReplayCover(url: url, fallbackText: fallbackText, size: size, shape: shape, pixels: pixels, elevated: elevated)
        }
    }
}

/// One card of the Replay year story over the rotated mesh backdrop.
struct ReplayYearSlideContent: View {
    let slide: ReplayYearSlide
    let year: ReplayYearModel
    let palette: MeshPalette
    let clock: SlideClock

    static let chromeHeight: CGFloat = 104

    var body: some View {
        let accent = ReplayYearPalette.accent(of: palette)
        let confetti = ReplayYearPalette.confetti(of: palette)

        VStack(alignment: .leading, spacing: 0) {
            switch slide {
            case .opener:
                YearOpenerSlide(year: year, confetti: confetti, clock: clock)
            case .minutes:
                YearMinutesSlide(year: year, accent: accent, confetti: confetti, clock: clock)
            case .busiestDay:
                YearBusiestDaySlide(year: year, accent: accent, clock: clock)
            case .clock:
                YearClockSlide(year: year, accent: accent, clock: clock)
            case .genres:
                YearGenresSlide(year: year, accent: accent, clock: clock)
            case .artistReveal:
                YearArtistRevealSlide(year: year, accent: accent, confetti: confetti, clock: clock)
            case .topArtists:
                YearRankListSlide(
                    title: ReplayYearStrings.topArtists,
                    rows: replayArtistRows(for: year.summary, limit: 5),
                    circular: true,
                    accent: accent,
                    clock: clock
                )
            case .songReveal:
                YearSongRevealSlide(year: year, accent: accent, confetti: confetti, clock: clock)
            case .topSongs:
                YearRankListSlide(
                    title: ReplayYearStrings.topSongs,
                    rows: Array(replaySongRows(for: year.summary, limit: 5).dropFirst()),
                    circular: false,
                    accent: accent,
                    clock: clock
                )
            case .albums:
                YearRankListSlide(
                    title: ReplayYearStrings.albums,
                    rows: replayAlbumRows(for: year.summary, limit: 5),
                    circular: false,
                    accent: accent,
                    clock: clock
                )
            case .months:
                YearMonthsSlide(year: year, accent: accent, clock: clock)
            case .discovery:
                YearDiscoverySlide(year: year, accent: accent, clock: clock)
            case .summary:
                YearSummarySlide(year: year, accent: accent, clock: clock)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 22)
        .padding(.top, Self.chromeHeight + 6)
        .padding(.bottom, 72)
        .foregroundStyle(.white)
    }
}

// MARK: - 1. Opener ("Your 2026 in BitChord")

private struct YearOpenerSlide: View {
    let year: ReplayYearModel
    let confetti: [Color]
    let clock: SlideClock

    var body: some View {
        let reveal = ReplayYearSlide.opener.revealAtMs
        ReplayYearKineticText(
            runs: [ReplayHeadlineRun(L10n.replayYearOpener(String(year.year)), bold: true)],
            start: 120,
            fontSize: 30,
            clock: clock
        )
        Spacer().frame(height: 12)
        ZStack {
            YearCoverWall(summary: year.summary, start: 60, clock: clock)
            RadialGradient(
                stops: [
                    .init(color: .black.opacity(0.68), location: 0),
                    .init(color: .black.opacity(0.30), location: 0.7),
                    .init(color: .clear, location: 1),
                ],
                center: .center,
                startRadius: 0,
                endRadius: 210
            )
            ReplayYearBurst(at: reveal, colors: confetti, clock: clock)
            HStack(spacing: 0) {
                let digits = Array(String(year.year))
                ForEach(Array(digits.enumerated()), id: \.offset) { index, ch in
                    Text(String(ch))
                        .font(.system(size: 112, weight: .black))
                        .tracking(-3)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 14, y: 4)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .slideSlam(clock: clock, start: 380 + Int64(index) * 190, fromScale: 3.2)
                }
            }
            .slideShake(clock: clock, at: reveal)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        Spacer().frame(height: 12)
        Text(ReplayYearStrings.openerDetail)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.white.opacity(0.8))
            .slideEnter(clock: clock, start: reveal + 300)
        Spacer().frame(height: 8)
    }
}

private struct YearCoverWall: View {
    let summary: ReplaySummary
    let start: Int64
    let clock: SlideClock

    private static let coverSize: CGFloat = 96
    private static let gap: CGFloat = 10
    private static let speedPointsPerSec: Double = 16

    var body: some View {
        let art = orderedDistinctArt()
        if !art.isEmpty {
            let rows = (0..<3).map { r in
                let own = art.enumerated().compactMap { $0.offset % 3 == r ? $0.element : nil }
                if !own.isEmpty { return own }
                let shift = r % art.count
                return Array(art.dropFirst(shift)) + Array(art.prefix(shift))
            }
            let p = ReplayYearCurves.easeOutCubic(ReplayYearCurves.window(clock.elapsedMs, start: start, duration: 1_500))
            let wallScale = clock.reduceMotion ? 1.0 : (1.18 - 0.18 * p)
            let wallAlpha = clock.reduceMotion ? 0.6 : 0.6 * ReplayYearCurves.easeOutCubic(min(1, p * 1.8))

            GeometryReader { proxy in
                VStack(alignment: .leading, spacing: Self.gap) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { r, covers in
                        wallRow(row: r, covers: covers)
                    }
                }
                .frame(width: proxy.size.width + 180, height: proxy.size.height, alignment: .center)
                .offset(x: -90)
                .rotationEffect(.degrees(-9))
                .scaleEffect(wallScale)
                .opacity(wallAlpha)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.2),
                        .init(color: .black, location: 0.8),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func wallRow(row r: Int, covers: [String]) -> some View {
        let _ = clock.beat(start + Int64(r) * 120 + 360, .tick)
        let leftward = r.isMultiple(of: 2)
        let repeated = (0..<(covers.count + 10)).map { covers[$0 % covers.count] }
        let step = Self.coverSize + Self.gap
        let run = CGFloat(covers.count) * step
        let drift = clock.reduceMotion ? 0 : CGFloat((clock.elapsedMs * Self.speedPointsPerSec / 1_000.0).truncatingRemainder(dividingBy: Double(run)))
        let sweep = clock.reduceMotion
            ? 0
            : CGFloat(1 - ReplayYearCurves.easeOutCubic(ReplayYearCurves.window(clock.elapsedMs, start: start + Int64(r) * 120, duration: 1_100))) * 340
        let xOffset = leftward ? (sweep - drift - step) : (drift - run - sweep)

        return HStack(spacing: Self.gap) {
            ForEach(Array(repeated.enumerated()), id: \.offset) { _, url in
                YearCoverView(
                    url: url,
                    fallbackText: "",
                    size: Self.coverSize,
                    shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                    pixels: ArtworkSize.card
                )
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .offset(x: xOffset)
    }

    private func orderedDistinctArt() -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for url in summary.songs.compactMap(\.song.thumbnailUrl) + summary.albums.compactMap(\.artworkUrl) {
            if seen.insert(url).inserted {
                result.append(url)
                if result.count >= 21 { break }
            }
        }
        return result
    }
}

// MARK: - 2. Minutes ("This year you listened for")

private struct YearMinutesSlide: View {
    let year: ReplayYearModel
    let accent: Color
    let confetti: [Color]
    let clock: SlideClock

    var body: some View {
        let summary = year.summary
        let reveal = ReplayYearSlide.minutes.revealAtMs
        let countDuration: Int64 = 1_900
        let landed = reveal + countDuration
        let punchProgress = ReplayYearCurves.window(clock.elapsedMs, start: landed, duration: 360)
        let punchScale = clock.reduceMotion ? 1.0 : (1.0 + 0.14 * sin(punchProgress * .pi))

        let _ = clock.beat(landed, .slam)
        ReplayYearKineticText(
            runs: [ReplayHeadlineRun(ReplayYearStrings.minutesStart, bold: true)],
            start: 120,
            fontSize: 30,
            clock: clock
        )
        Spacer(minLength: 12)
        ZStack(alignment: .leading) {
            ReplayYearOrbitRings(start: reveal, color: accent, clock: clock)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
            ReplayYearBurst(at: landed, colors: confetti, clock: clock)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: -6) {
                let digits = replayGrouped(summary.minutes).count
                ReplayYearCountUp(
                    target: summary.minutes,
                    start: reveal,
                    duration: countDuration,
                    fontSize: digits > 6 ? 84 : 104,
                    clock: clock,
                    format: replayGrouped
                )
                .slideEnter(clock: clock, start: reveal, duration: 320, fromY: 0, fromScale: 0.6)
                .scaleEffect(punchScale, anchor: .leading)

                Text(ReplayYearStrings.minutesWord(count: Int(max(0, summary.minutes))))
                    .font(.system(size: 40, weight: .black))
                    .tracking(-1.5)
                    .foregroundStyle(accent)
                    .slideEnter(clock: clock, start: reveal + 250)
            }
            .slideShake(clock: clock, at: landed)
        }
        Spacer(minLength: 12)

        if let amount = replayListeningSpan(minutes: summary.minutes) {
            ReplayYearKineticText(
                runs: [
                    ReplayHeadlineRun(ReplayYearStrings.minutesDaysStart + " ", bold: false),
                    ReplayHeadlineRun(amount, bold: true),
                    ReplayHeadlineRun(" " + ReplayYearStrings.minutesDaysEnd, bold: false),
                ],
                start: landed + 450,
                fontSize: 26,
                clock: clock
            )
        }
    }
}

// MARK: - 3. Busiest Day ("Your biggest day was")

private struct YearBusiestDaySlide: View {
    let year: ReplayYearModel
    let accent: Color
    let clock: SlideClock

    var body: some View {
        let reveal = ReplayYearSlide.busiestDay.revealAtMs
        if let busiest = year.summary.busiestDay {
            ReplayYearKineticText(
                runs: [ReplayHeadlineRun(ReplayYearStrings.busiestStart, bold: true)],
                start: 120,
                fontSize: 30,
                clock: clock
            )
            Spacer().frame(height: 10)
            Text(replayFormatDay(busiest, locale: ReplayText.locale))
                .font(.system(size: 56, weight: .black))
                .tracking(-2.2)
                .foregroundStyle(accent)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .slideSlam(clock: clock, start: reveal, fromScale: 2.2)
            Spacer().frame(height: 18)
            YearActivityGrid(year: year, busiest: busiest, accent: accent, reveal: reveal, clock: clock)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Spacer().frame(height: 14)
            Text(ReplayYearStrings.busiestMinutes(replayGrouped(year.summary.busiestDayMs / 60_000)))
                .font(.system(size: 19, weight: .semibold))
                .slideEnter(clock: clock, start: reveal + 500)
            if let song = year.data.busiestDaySong {
                Spacer().frame(height: 10)
                HStack(spacing: 12) {
                    YearCoverView(
                        url: song.thumbnailUrl,
                        fallbackText: song.title,
                        size: 44,
                        shape: RoundedRectangle(cornerRadius: 5, style: .continuous),
                        pixels: ArtworkSize.row
                    )
                    Text(ReplayYearStrings.busiestSong(song.title))
                        .font(.system(size: 18, weight: .medium))
                        .lineLimit(2)
                }
                .slideEnter(clock: clock, start: reveal + 850)
            }
        }
    }
}

private struct YearActivityGrid: View {
    let year: ReplayYearModel
    let busiest: String
    let accent: Color
    let reveal: Int64
    let clock: SlideClock

    var body: some View {
        let calendar = GregorianCalendarCache.shared
        let maxDay = max(1, year.data.dayMs.values.max() ?? 1)
        let target: (m: Int, d: Int)? = Self.parseMonthDay(busiest)
        let labels = calendar.veryShortStandaloneMonthSymbols

        HStack(alignment: .center, spacing: 6) {
            VStack(spacing: 0) {
                ForEach(0..<12, id: \.self) { m in
                    Text(m < labels.count ? labels[m] : "")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxHeight: .infinity)
                        .slideEnter(clock: clock, start: 200 + Int64(m) * 70, fromY: 0, fromX: -12)
                }
            }
            Canvas { ctx, size in
                let t = clock.elapsedMs
                let rowH = size.height / 12.0
                let cell = min(size.width / 31.0, rowH)
                let gap = cell * 0.18
                let box = max(1, cell - gap)

                for m in 0..<12 {
                    let rowIn = ReplayYearCurves.easeOutCubic(ReplayYearCurves.window(t, start: 200 + Int64(m) * 70, duration: 420))
                    guard rowIn > 0 else { continue }
                    let daysInMonth = calendar.daysInMonth(month: m + 1, year: year.year)
                    let y = CGFloat(m) * rowH + (rowH - box) * 0.5
                    for d in 0..<daysInMonth {
                        let key = String(format: "%04d-%02d-%02d", year.year, m + 1, d + 1)
                        let ms = year.data.dayMs[key] ?? 0
                        let fraction = CGFloat(ms) / CGFloat(maxDay)
                        let lit = ms > 0 ? (0.25 + 0.75 * Double(fraction)) : 0.08
                        let rect = CGRect(x: CGFloat(d) * cell, y: y, width: box, height: box)
                        let baseColor = (ms > 0 ? accent : .white).opacity(lit * rowIn)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: box * 0.28), with: .color(baseColor))
                    }
                }

                if let target {
                    let p = ReplayYearCurves.window(t, start: reveal, duration: 900)
                    guard p > 0 else { return }
                    let cx = CGFloat(target.d) * cell + box * 0.5
                    let cy = CGFloat(target.m) * rowH + rowH * 0.5
                    let rect = CGRect(x: cx - box * 0.5, y: cy - box * 0.5, width: box, height: box)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: box * 0.28), with: .color(.white))
                    let ring = clock.reduceMotion ? 0 : ReplayYearCurves.easeOutCubic(p)
                    if ring > 0.01 && ring < 0.99 {
                        let radius = box * (1.0 + ring * 6.0)
                        let circle = Path(ellipseIn: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))
                        ctx.stroke(circle, with: .color(.white.opacity(1 - ring)), lineWidth: 2)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private static func parseMonthDay(_ iso: String) -> (Int, Int)? {
        let parts = iso.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]), m >= 1, d >= 1 else { return nil }
        return (m - 1, d - 1)
    }
}

@MainActor
private enum GregorianCalendarCache {
    private static var cached: GregorianHelper?

    static var shared: GregorianHelper {
        let locale = ReplayText.locale
        if let cached, cached.calendar.locale == locale { return cached }
        let helper = GregorianHelper(locale: locale)
        cached = helper
        return helper
    }

    struct GregorianHelper {
        let calendar: Calendar
        let veryShortStandaloneMonthSymbols: [String]
        let abbreviations: [String]

        init(locale: Locale) {
            var cal = Calendar(identifier: .gregorian)
            cal.locale = locale
            self.calendar = cal
            self.abbreviations = cal.shortMonthSymbols.map { $0.uppercased(with: locale) }
            self.veryShortStandaloneMonthSymbols = cal.veryShortStandaloneMonthSymbols
        }

        func daysInMonth(month: Int, year: Int) -> Int {
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = 1
            guard let date = calendar.date(from: comps),
                  let range = calendar.range(of: .day, in: .month, for: date) else {
                return 30
            }
            return range.count
        }
    }
}

// MARK: - 4. Clock ("You came alive around")

private struct YearClockSlide: View {
    let year: ReplayYearModel
    let accent: Color
    let clock: SlideClock

    private static let barStart: Int64 = 150
    private static let barStagger: Int64 = 45
    private static let barGrow: Int64 = 520

    var body: some View {
        let reveal = ReplayYearSlide.clock.revealAtMs
        if let peak = year.summary.peakHour, let personality = year.personality {
            let maxHour = max(1, year.summary.hourOfDay.max() ?? 1)
            let fractions = (0..<24).map { h in
                Double(h < year.summary.hourOfDay.count ? year.summary.hourOfDay[h] : 0) / Double(maxHour)
            }
            let _ = registerDialTicks()

            ReplayYearKineticText(
                runs: [ReplayHeadlineRun(ReplayYearStrings.clockStart, bold: true)],
                start: 120,
                fontSize: 30,
                clock: clock
            )
            Spacer(minLength: 12)
            ZStack {
                Canvas { ctx, size in
                    let t = clock.elapsedMs
                    let outer = min(size.width, size.height) * 0.5
                    let inner = outer * 0.42
                    let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

                    for h in 0..<24 {
                        let grow = ReplayYearCurves.easeOutBack(
                            ReplayYearCurves.window(t, start: Self.barStart + Int64(h) * Self.barStagger, duration: Self.barGrow)
                        )
                        guard grow > 0 else { continue }
                        let angle = (Double(h) / 24.0) * 2 * Double.pi - Double.pi * 0.5
                        let length = (outer - inner) * (0.12 + 0.88 * fractions[h]) * grow
                        let isPeak = h == peak
                        let pulse = (isPeak && !clock.reduceMotion && t > Double(reveal))
                            ? (1.0 + 0.08 * sin((t - Double(reveal)) / 160.0))
                            : 1.0
                        let start = CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner)
                        let end = CGPoint(
                            x: center.x + cos(angle) * (inner + length * pulse),
                            y: center.y + sin(angle) * (inner + length * pulse)
                        )
                        var path = Path()
                        path.move(to: start)
                        path.addLine(to: end)
                        let color = (isPeak && t > Double(reveal)) ? accent : .white.opacity(0.55)
                        ctx.stroke(
                            path,
                            with: .color(color),
                            style: StrokeStyle(lineWidth: isPeak ? 9 : 5, lineCap: .round)
                        )
                    }
                }
                Text(ReplayText.hour(peak))
                    .font(.system(size: 32, weight: .black))
                    .tracking(-1)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .slideSlam(clock: clock, start: reveal, fromScale: 2.0)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1.15, contentMode: .fit)
            Spacer(minLength: 12)

            let info = ReplayYearStrings.personality(personality)
            Text(info.title)
                .font(.system(size: 46, weight: .black))
                .tracking(-1.5)
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .slideEnter(clock: clock, start: reveal + 650, fromY: 0, fromScale: 0.5, haptic: .tap)
            Spacer().frame(height: 8)
            Text(info.detail)
                .font(.system(size: 19, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .slideEnter(clock: clock, start: reveal + 1_000)
        }
    }

    private func registerDialTicks() {
        for h in 0..<24 {
            clock.beat(Self.barStart + Int64(h) * Self.barStagger + (Self.barGrow * 45) / 100, .tick)
        }
    }
}

// MARK: - 5. Genres ("Your sound this year")

private struct YearGenresSlide: View {
    let year: ReplayYearModel
    let accent: Color
    let clock: SlideClock

    var body: some View {
        let reveal = ReplayYearSlide.genres.revealAtMs
        let genres = Array(year.summary.genres.prefix(5))
        ReplayYearKineticText(
            runs: [ReplayHeadlineRun(ReplayYearStrings.genresStart, bold: true)],
            start: 120,
            fontSize: 30,
            clock: clock
        )
        Spacer(minLength: 12)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(genres.enumerated()), id: \.offset) { index, genre in
                let size: CGFloat = index == 0 ? 64 : 54
                let row = HStack(alignment: .bottom, spacing: 8) {
                    Text("\(index + 1)")
                        .font(.system(size: size * 0.42, weight: .black))
                        .foregroundStyle(accent)
                        .padding(.bottom, 6)
                    Text(genre.title.prefix(1).uppercased() + genre.title.dropFirst())
                        .font(.system(size: size, weight: .black))
                        .tracking(-2.5)
                        .foregroundStyle(index == 0 ? accent : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                }
                .slideEnter(
                    clock: clock,
                    start: reveal + Int64(index) * 240,
                    duration: 620,
                    fromY: 0,
                    fromX: index.isMultiple(of: 2) ? -300 : 300,
                    fromRotation: index.isMultiple(of: 2) ? -8 : 8,
                    haptic: .tap
                )
                if index == 0 {
                    row.slideBreathe(clock: clock, start: reveal + 700)
                } else {
                    row
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        Spacer(minLength: 0)
    }
}

// MARK: - 6. Artist Reveal ("Your top artist this year was…")

private struct YearArtistRevealSlide: View {
    let year: ReplayYearModel
    let accent: Color
    let confetti: [Color]
    let clock: SlideClock

    var body: some View {
        let reveal = ReplayYearSlide.artistReveal.revealAtMs
        if let top = year.summary.artists.first {
            ReplayYearKineticText(
                runs: [ReplayHeadlineRun(ReplayYearStrings.artistStart, bold: true)],
                start: 120,
                fontSize: 30,
                clock: clock
            )
            ZStack {
                let runners = Array(year.summary.artists.dropFirst().prefix(4).reversed())
                let step = runners.isEmpty ? Int64(0) : min(420, (reveal - 1_500) / Int64(runners.count))
                ForEach(Array(runners.enumerated()), id: \.offset) { index, runner in
                    let rank = runners.count - index + 1
                    let from = 1_500 + Int64(index) * step
                    runnerLine(rank: rank, name: runner.title, from: from, duration: max(1, step))
                }
                ReplayYearOrbitRings(start: reveal, color: accent, clock: clock)
                    .frame(width: 300, height: 300)
                ReplayYearBurst(at: reveal + 380, colors: confetti, clock: clock)
                    .frame(width: 340, height: 340)
                YearCoverView(
                    url: top.artworkUrl,
                    fallbackText: top.title,
                    size: 210,
                    shape: Circle(),
                    pixels: ArtworkSize.header,
                    elevated: true
                )
                .slideBreathe(clock: clock, start: reveal + 900)
                .slideSlam(clock: clock, start: reveal, fromScale: 2.4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ReplayYearKineticText(
                runs: [ReplayHeadlineRun(top.title, bold: true)],
                start: reveal + 420,
                fontSize: 44,
                tracking: -1.5,
                clock: clock
            )
            Spacer().frame(height: 8)
            Text("\(ReplayYearStrings.minutesTogether(replayGrouped(top.ms / 60_000)))  ·  \(ReplayText.plays(top.plays))")
                .font(.system(size: 19, weight: .semibold))
                .slideEnter(clock: clock, start: reveal + 900)
        }
    }

    private func runnerLine(rank: Int, name: String, from: Int64, duration: Int64) -> some View {
        let _ = clock.beat(from + duration / 2, .tap)
        let p = ReplayYearCurves.window(clock.elapsedMs, start: from, duration: duration)
        let alpha = (p <= 0 || p >= 1) ? 0.0 : sin(p * .pi)
        let s = clock.reduceMotion ? 1.0 : (0.7 + 0.5 * p)
        return Text("#\(rank)  \(name)")
            .font(.system(size: 32, weight: .black))
            .tracking(-1)
            .lineLimit(1)
            .foregroundStyle(.white.opacity(0.9))
            .opacity(alpha)
            .scaleEffect(s)
    }
}

// MARK: - 7 / 9 / 10. Ranked Lists (Top Artists, Other Top Songs, Albums)

private struct YearRankListSlide: View {
    let title: String
    let rows: [ReplayRow]
    let circular: Bool
    let accent: Color
    let clock: SlideClock

    private static let reveal: Int64 = 900

    var body: some View {
        ReplayYearKineticText(
            runs: [ReplayHeadlineRun(title, bold: true)],
            start: 120,
            fontSize: 30,
            clock: clock
        )
        Spacer(minLength: 12)
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(rows.enumerated()), id: \.element.key) { index, row in
                let lead = index == 0
                let artSize: CGFloat = lead ? 92 : 60
                HStack(spacing: 0) {
                    Text("\(row.rank)")
                        .font(.system(size: lead ? 44 : 30, weight: .black))
                        .tracking(-1)
                        .foregroundStyle(lead ? accent : .white.opacity(0.85))
                        .frame(width: 42, alignment: .leading)
                    Group {
                        if circular {
                            YearCoverView(
                                url: row.artworkUrl,
                                fallbackText: row.title,
                                size: artSize,
                                shape: Circle(),
                                pixels: lead ? ArtworkSize.card : ArtworkSize.row,
                                elevated: lead
                            )
                        } else {
                            YearCoverView(
                                url: row.artworkUrl,
                                fallbackText: row.title,
                                size: artSize,
                                shape: RoundedRectangle(cornerRadius: 6, style: .continuous),
                                pixels: lead ? ArtworkSize.card : ArtworkSize.row,
                                elevated: lead
                            )
                        }
                    }
                    .modifier(OptionalBreatheModifier(enabled: lead, start: Self.reveal + 700, clock: clock))
                    Spacer().frame(width: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title)
                            .font(.system(size: lead ? 23 : 18, weight: .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let subtitle = row.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.white.opacity(0.7))
                                .lineLimit(1)
                        }
                    }
                }
                .slideEnter(
                    clock: clock,
                    start: Self.reveal + Int64(index) * 170,
                    duration: 600,
                    fromY: 0,
                    fromX: 140,
                    fromRotation: 3,
                    haptic: .tap
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Spacer(minLength: 0)
    }
}

private struct OptionalBreatheModifier: ViewModifier {
    let enabled: Bool
    let start: Int64
    let clock: SlideClock

    func body(content: Content) -> some View {
        if enabled {
            content.slideBreathe(clock: clock, start: start)
        } else {
            content
        }
    }
}

// MARK: - 8. Song Reveal ("And your song of the year…")

private struct YearSongRevealSlide: View {
    let year: ReplayYearModel
    let accent: Color
    let confetti: [Color]
    let clock: SlideClock

    private static let typeDelay: Int64 = 250
    private static let typeMs: Int64 = 38
    private static let maxTypedHaptics = 40

    var body: some View {
        let reveal = ReplayYearSlide.songReveal.revealAtMs
        if let top = year.summary.songs.first {
            let song = top.song
            let _ = registerTypingTicks(count: song.title.count, reveal: reveal)

            ReplayYearKineticText(
                runs: [ReplayHeadlineRun(ReplayYearStrings.songStart, bold: true)],
                start: 120,
                fontSize: 30,
                clock: clock
            )
            ZStack {
                let t = clock.elapsedMs
                let mysteryAlpha = 1 - ReplayYearCurves.window(t, start: reveal - 120, duration: 160)
                let mysteryScale = clock.reduceMotion ? 1.0 : (0.92 + 0.05 * sin(t / 180.0))
                let mysteryRot = clock.reduceMotion ? 0.0 : sin(t / 260.0) * 3.0

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.white.opacity(0.14))
                    .frame(width: 230, height: 230)
                    .overlay {
                        Text(verbatim: "?")
                            .font(.system(size: 110, weight: .black))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .scaleEffect(mysteryScale)
                    .rotationEffect(.degrees(mysteryRot))
                    .opacity(mysteryAlpha)

                ReplayYearOrbitRings(start: reveal, color: accent, clock: clock)
                    .frame(width: 310, height: 310)
                ReplayYearBurst(at: reveal + 300, colors: confetti, clock: clock, seed: 11)
                    .frame(width: 340, height: 340)

                let flipP = ReplayYearCurves.easeOutCubic(ReplayYearCurves.window(t, start: reveal, duration: 420))
                let flipAngle = clock.reduceMotion ? 0.0 : 90.0 * (1.0 - flipP)
                YearCoverView(
                    url: song.thumbnailUrl,
                    fallbackText: song.title,
                    size: 232,
                    shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                    pixels: ArtworkSize.header,
                    elevated: true
                )
                .slideBreathe(clock: clock, start: reveal + 900)
                .rotation3DEffect(.degrees(flipAngle), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
                .slideSlam(clock: clock, start: reveal, fromScale: 1.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            let shownChars = Self.typedCharacterCount(
                total: song.title.count,
                elapsedMs: clock.elapsedMs,
                reveal: reveal,
                reduceMotion: clock.reduceMotion
            )
            Text(String(song.title.prefix(shownChars)))
                .font(.system(size: 40, weight: .black))
                .tracking(-1.2)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
            Text(song.artist)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .slideEnter(clock: clock, start: reveal + 600)
            Spacer().frame(height: 6)
            Text(ReplayYearStrings.playedTimes(count: top.plays, formatted: replayGrouped(Int64(top.plays))))
                .font(.system(size: 19, weight: .semibold))
                .slideEnter(clock: clock, start: reveal + 900)
        }
    }

    private static func typedCharacterCount(total: Int, elapsedMs: Double, reveal: Int64, reduceMotion: Bool) -> Int {
        if reduceMotion { return total }
        let raw = (elapsedMs - Double(reveal + Self.typeDelay)) / Double(Self.typeMs)
        return min(total, max(0, Int(raw)))
    }

    private func registerTypingTicks(count: Int, reveal: Int64) {
        let cap = min(count, Self.maxTypedHaptics)
        guard cap >= 1 else { return }
        for i in 1...cap {
            clock.beat(reveal + Self.typeDelay + Int64(i) * Self.typeMs, .tick)
        }
    }
}

// MARK: - 11. Months ("Your year, month by month")

private struct YearMonthsSlide: View {
    let year: ReplayYearModel
    let accent: Color
    let clock: SlideClock

    private static let cardSize: CGFloat = 156
    private static let cardGap: CGFloat = 14
    private static let ribbonStart: Int64 = 1_500
    private static let ribbonDuration: Int64 = 9_000

    var body: some View {
        let tops = year.data.monthTops
        let abbreviations = GregorianCalendarCache.shared.abbreviations
        ReplayYearKineticText(
            runs: [ReplayHeadlineRun(ReplayYearStrings.months, bold: true)],
            start: 120,
            fontSize: 30,
            clock: clock
        )
        Spacer(minLength: 12)
        GeometryReader { proxy in
            let horizontalInset: CGFloat = 24
            let totalWidth = Self.cardSize * CGFloat(tops.count)
                + Self.cardGap * CGFloat(max(0, tops.count - 1))
                + horizontalInset * 2
            let travel = max(0, totalWidth - proxy.size.width)
            let _ = registerRibbonTicks(travel: travel)
            let p = clock.reduceMotion
                ? pagedRibbon(travel: travel, width: proxy.size.width)
                : ReplayYearCurves.easeInOutCubic(
                    ReplayYearCurves.window(clock.elapsedMs, start: Self.ribbonStart, duration: Self.ribbonDuration)
                )

            HStack(alignment: .top, spacing: Self.cardGap) {
                ForEach(Array(tops.enumerated()), id: \.element.id) { index, top in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(monthAbbrev(top.month.month, symbols: abbreviations))
                            .font(.system(size: 28, weight: .black))
                            .foregroundStyle(accent)
                        YearCoverView(
                            url: top.song.song.thumbnailUrl,
                            fallbackText: top.song.song.title,
                            size: Self.cardSize,
                            shape: RoundedRectangle(cornerRadius: 8, style: .continuous),
                            pixels: ArtworkSize.card,
                            elevated: true
                        )
                        Text(top.song.song.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .frame(width: Self.cardSize)
                    .slideEnter(
                        clock: clock,
                        start: 500 + Int64(index) * 90,
                        fromY: 60,
                        fromRotation: index.isMultiple(of: 2) ? -6 : 6
                    )
                    .rotationEffect(.degrees(index.isMultiple(of: 2) ? -2 : 2))
                }
            }
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, 6)
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: -travel * CGFloat(p))
        }
        .padding(.horizontal, -24)
        .frame(height: Self.cardSize + 84)
        .clipped()
        Spacer(minLength: 0)
    }

    /// With Reduce Motion the strip turns in whole pages instead of gliding, so every month shows.
    private func pagedRibbon(travel: CGFloat, width: CGFloat) -> Double {
        guard travel > 0, !clock.still else { return 0 }
        let turns = (travel / max(width - Self.cardSize, Self.cardSize)).rounded(.up)
        let passed = ReplayYearCurves.window(clock.elapsedMs, start: Self.ribbonStart, duration: Self.ribbonDuration)
        return min((Double(passed) * Double(turns + 1)).rounded(.down) / Double(turns), 1)
    }

    private func monthAbbrev(_ month: Int, symbols: [String]) -> String {
        let index = month - 1
        guard symbols.indices.contains(index) else { return String(month) }
        return symbols[index]
    }

    private func registerRibbonTicks(travel: CGFloat) {
        guard travel > 0 else { return }
        let step = Self.cardSize + Self.cardGap
        let passes = Int(travel / step)
        guard passes >= 1 else { return }
        for k in 1...passes {
            let y = Double(step * CGFloat(k)) / Double(travel)
            let p = ReplayYearCurves.inverseEaseInOutCubic(y: y)
            clock.beat(Self.ribbonStart + Int64(Double(Self.ribbonDuration) * p), .tick)
        }
    }
}

// MARK: - 12. Discovery ("This year you explored")

private struct YearDiscoverySlide: View {
    let year: ReplayYearModel
    let accent: Color
    let clock: SlideClock

    var body: some View {
        let summary = year.summary
        let reveal = ReplayYearSlide.discovery.revealAtMs
        let stats: [(count: Int, word: String)] = [
            (summary.distinctSongs, ReplayYearStrings.songsWord(count: summary.distinctSongs)),
            (summary.distinctArtists, ReplayYearStrings.artistsWord(count: summary.distinctArtists)),
            (summary.distinctAlbums, ReplayYearStrings.albumsWord(count: summary.distinctAlbums)),
        ].filter { $0.count > 0 }

        ReplayYearKineticText(
            runs: [ReplayHeadlineRun(ReplayYearStrings.discoveryStart, bold: true)],
            start: 120,
            fontSize: 30,
            clock: clock
        )
        Spacer(minLength: 12)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(stats.enumerated()), id: \.offset) { index, stat in
                let start = reveal + Int64(index) * 550
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    ReplayYearCountUp(
                        target: Int64(stat.count),
                        start: start,
                        duration: 1_300,
                        fontSize: 76,
                        color: index == 0 ? accent : .white,
                        clock: clock,
                        format: replayGrouped
                    )
                    Text(stat.word)
                        .font(.system(size: 28, weight: .black))
                        .tracking(-0.5)
                }
                .slideEnter(clock: clock, start: start, fromY: 0, fromX: -160)
            }
        }
        Spacer(minLength: 0)
    }
}

// MARK: - 13. Summary ("Your 2026")

private struct YearSummarySlide: View {
    let year: ReplayYearModel
    let accent: Color
    let clock: SlideClock

    var body: some View {
        let summary = year.summary
        let artist = summary.artists.first

        HStack(alignment: .center, spacing: 16) {
            if let artist {
                YearCoverView(
                    url: artist.artworkUrl ?? summary.songs.first?.song.thumbnailUrl,
                    fallbackText: artist.title,
                    size: 112,
                    shape: Circle(),
                    pixels: ArtworkSize.card,
                    elevated: true
                )
                .slideSlam(clock: clock, start: 200, fromScale: 1.8)
            } else {
                YearCoverView(
                    url: summary.songs.first?.song.thumbnailUrl,
                    fallbackText: "",
                    size: 112,
                    shape: RoundedRectangle(cornerRadius: 8, style: .continuous),
                    pixels: ArtworkSize.card,
                    elevated: true
                )
                .slideSlam(clock: clock, start: 200, fromScale: 1.8)
            }
            Text(ReplayYearStrings.summaryTitle(String(year.year)))
                .font(.system(size: 42, weight: .black))
                .tracking(-1.5)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .slideEnter(clock: clock, start: 450)
        }
        Spacer().frame(height: 26)
        HStack(alignment: .top, spacing: 14) {
            summaryColumn(
                title: ReplayYearStrings.summaryArtists,
                names: Array(summary.artists.prefix(5).map(\.title)),
                start: 700,
                accent: accent
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            summaryColumn(
                title: ReplayYearStrings.summarySongs,
                names: Array(summary.songs.prefix(5).map(\.song.title)),
                start: 950,
                accent: accent
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Spacer(minLength: 0)
        HStack(alignment: .top, spacing: 14) {
            summaryStat(
                label: ReplayYearStrings.summaryMinutes,
                value: replayGrouped(summary.minutes),
                start: 1_900
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            if let genre = summary.genres.first {
                summaryStat(
                    label: L10n.topGenre,
                    value: genre.title.prefix(1).uppercased() + genre.title.dropFirst(),
                    start: 2_100
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func summaryColumn(title: String, names: [String], start: Int64, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(0.7))
                .slideEnter(clock: clock, start: start)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    HStack(spacing: 0) {
                        Text("\(index + 1)")
                            .font(.system(size: 17, weight: .black))
                            .foregroundStyle(accent)
                            .frame(width: 20, alignment: .leading)
                        Text(name)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .slideEnter(clock: clock, start: start + 120 + Int64(index) * 110, fromY: 18)
                }
            }
        }
    }

    private func summaryStat(label: String, value: String, start: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(0.7))
            Text(value)
                .font(.system(size: 30, weight: .black))
                .tracking(-0.8)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .slideEnter(clock: clock, start: start, fromScale: 0.7)
    }
}

// MARK: - Palette Accent Helpers

enum ReplayYearPalette {
    static func accent(of palette: MeshPalette) -> Color {
        var bestHSL: (h: CGFloat, s: CGFloat, l: CGFloat)?
        var bestScore: CGFloat = -1
        for color in palette.colors {
            let hsl = colorHSL(color.color)
            let score = hsl.s * (1 - abs(hsl.l - 0.5))
            if score > bestScore {
                bestScore = score
                bestHSL = hsl
            }
        }
        guard let best = bestHSL else { return .white }
        return Color(replayHue: Double(best.h) / 360.0, saturation: Double(max(best.s, 0.55)), lightness: 0.72)
    }

    static func confetti(of palette: MeshPalette) -> [Color] {
        palette.colors.map { tc in
            let hsl = colorHSL(tc.color)
            return Color(replayHue: Double(hsl.h) / 360.0, saturation: Double(max(hsl.s, 0.60)), lightness: 0.68)
        } + [.white]
    }

    private static func colorHSL(_ color: Color) -> (h: CGFloat, s: CGFloat, l: CGFloat) {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return (0, 0, 0.5) }
        let mx = max(r, max(g, b))
        let mn = min(r, min(g, b))
        let l = (mx + mn) * 0.5
        if mx == mn { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        let rawH: CGFloat
        if mx == r {
            rawH = (g - b) / d + (g < b ? 6 : 0)
        } else if mx == g {
            rawH = (b - r) / d + 2
        } else {
            rawH = (r - g) / d + 4
        }
        let hue = (rawH * 60 + 360).truncatingRemainder(dividingBy: 360)
        return (hue, s, l)
    }
}

/// The year's minutes as days or hours, or nil under two hours, where the minutes already say it.
func replayListeningSpan(minutes: Int64) -> String? {
    let days = Double(minutes) / 1_440.0
    if days >= 1 { return ReplayYearStrings.minutesDaysValue(String(format: "%.1f", days)) }
    return minutes >= 120 ? ReplayYearStrings.minutesHoursValue(replayGrouped(minutes / 60)) : nil
}
