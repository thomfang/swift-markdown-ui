//
//  SwiftUIView.swift
//  swift-markdown-ui
//
//  Created by 唐海 on 11/5/24.
//

import SwiftUI

struct LatexView: View, Equatable {
    static func == (lhs: LatexView, rhs: LatexView) -> Bool {
        lhs.content == rhs.content
    }
    
    @Environment(\.theme) private var theme
    @Environment(\.textStyle) private var textStyle
    @State var image: PlatformSvgImage?
#if os(macOS)
    @State private var renderFailed = false
#endif
    let content: String
    
    private var attributes: AttributeContainer {
      var attributes = AttributeContainer()
      self.textStyle._collectAttributes(in: &attributes)
      return attributes
    }
    
    var fontSize: CGFloat {
        attributes.fontProperties?.size ?? 16
    }
    
    var cacheImage: PlatformSvgImage? {
        if image != nil { return image }
        return SVGCache.shared.read(key: content, fontSize: fontSize)
    }
    
    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            if let image = cacheImage {
                Image(platformImage: image).renderingMode(.template)
            } else {
#if os(macOS)
                Text(AttributedString(content, attributes: attributes))
                    .opacity(renderFailed ? 1 : 0)
                    .accessibilityHidden(!renderFailed)
#else
                Text(AttributedString(content, attributes: attributes))
                    .hidden()
#endif
            }
        }
        .task(id: content, {
            await readImage(content: content)
        })
    }
    
    func readImage(content: String) async {
        guard cacheImage == nil else {
            if cacheImage != image {
                image = cacheImage
            }
            return
        }
        guard SVGCache.shared.canKey(key: content) else {
#if os(macOS)
            renderFailed = true
#endif
            return
        }
        do {
            let image = try await LatexRenderer.image(with: content, fontSize: fontSize)
            if content == self.content {
                self.image = image
            }
        } catch let error {
            debugPrint(error)
#if os(macOS)
            renderFailed = true
#endif
        }
    }
}
