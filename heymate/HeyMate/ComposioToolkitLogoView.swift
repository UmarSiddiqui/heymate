//
//  ComposioToolkitLogoView.swift
//  HeyMate
//
//  Composio serves toolkit artwork as SVG. SwiftUI's AsyncImage does not
//  reliably turn those responses into an Image on macOS, while NSImage does.
//  Bundle artwork for passive prompts so their product identity
//  is available before a network read. Other artwork comes from the catalog.
//

import AppKit
import SwiftUI

struct ComposioToolkitLogoView: View {
    let toolkit: ComposioToolkit
    var isConnected = false
    /// Compact mode is for the notch suggestion card: flat white tile so
    /// dark brand marks (GitHub, Notion) stay legible on the matte surface.
    var compactSize: CGFloat?
    /// Side of the full tile. Rows and headers pass their own icon size;
    /// a fixed 50pt tile overflowed the 32pt slot in compact rows.
    var size: CGFloat = 50

    @State private var loadedLogo: (slug: String, image: NSImage?)?

    // Search Console uses its published product icon. The remaining marks
    // match the artwork from logos.composio.dev/api/<slug>.
    private static let bundledLogos = [
        "asana": "BrandAsana",
        "figma": "BrandFigma",
        "github": "BrandGitHub",
        "gmail": "BrandGmail",
        "google_search_console": "BrandGoogleSearchConsole",
        "googlecalendar": "BrandGoogleCalendar",
        "googledrive": "BrandGoogleDrive",
        "notion": "BrandNotion",
        "slack": "BrandSlack",
        "trello": "BrandTrello",
        "youtube": "BrandYouTube",
    ].compactMapValues { NSImage(named: NSImage.Name($0)) }

    private var bundledLogo: NSImage? { Self.bundledLogos[toolkit.slug.lowercased()] }
    private var logoImage: NSImage? {
        bundledLogo ?? (loadedLogo?.slug == toolkit.slug ? loadedLogo?.image : nil)
    }

    var body: some View {
        if let compactSize {
            compactBody(size: compactSize)
        } else {
            fullBody
        }
    }

    private func compactBody(size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
            .fill(Color.white)
            .frame(width: size, height: size)
            .overlay {
                if let image = logoImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.2)
                } else {
                    Text(toolkit.logoMonogram)
                        .font(DS.Fonts.title)
                        .foregroundStyle(Color.black)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .stroke(DS.Colors.borderStrong.opacity(0.6), lineWidth: 0.5)
            }
            .task(id: toolkit.slug) {
                await loadLogo()
            }
            .accessibilityHidden(true)
    }

    private var fullBody: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [toolkit.visualAccent.opacity(0.24), DS.Colors.surface3],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            Circle()
                .fill(toolkit.visualAccent.opacity(0.18))
                .frame(width: size * 0.64, height: size * 0.64)
                .blur(radius: size * 0.14)

            if let image = logoImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.18)
            } else if loadedLogo?.slug == toolkit.slug {
                Text(toolkit.logoMonogram)
                    .font(DS.Fonts.title)
                    .foregroundStyle(DS.Colors.textPrimary)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .tint(toolkit.visualAccent)
            }
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .stroke(toolkit.visualAccent.opacity(0.34), lineWidth: 1)
        )
        .shadow(color: toolkit.visualAccent.opacity(0.18), radius: size * 0.16, y: size * 0.06)
        .overlay(alignment: .bottomTrailing) {
            if isConnected {
                Circle()
                    .fill(DS.Colors.success)
                    .frame(width: 11, height: 11)
                    .overlay(Circle().stroke(DS.Colors.surface1, lineWidth: 2))
                    .offset(x: 2, y: 2)
            }
        }
        .task(id: toolkit.slug) {
            await loadLogo()
        }
        .accessibilityHidden(true)
    }

    private func loadLogo() async {
        guard bundledLogo == nil else { return }
        let slug = toolkit.slug

        for url in toolkit.logoCandidates {
            guard !Task.isCancelled else { return }
            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad
            request.timeoutInterval = 12

            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode),
                  let image = NSImage(data: data) else { continue }

            guard !Task.isCancelled else { return }
            loadedLogo = (slug, image)
            return
        }

        if !Task.isCancelled { loadedLogo = (slug, nil) }
    }
}

extension ComposioToolkit {
    var visualAccent: Color {
        let palette: [Color] = [
            Color(hex: "#60A5FA"),
            Color(hex: "#A78BFA"),
            Color(hex: "#F472B6"),
            Color(hex: "#22D3EE"),
            Color(hex: "#FBBF24"),
            Color(hex: "#34D399")
        ]
        let stableIndex = slug.utf8.reduce(UInt64(0)) { partial, byte in
            (partial &* 31) &+ UInt64(byte)
        }
        return palette[Int(stableIndex % UInt64(palette.count))]
    }

    fileprivate var logoMonogram: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.prefix(2).compactMap(\.first)
        return letters.isEmpty ? "•" : String(letters).uppercased()
    }
}
