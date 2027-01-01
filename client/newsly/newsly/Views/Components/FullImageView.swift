//
//  FullImageView.swift
//  newsly
//
//  Created by Assistant on 12/20/25.
//

import SwiftUI

enum FullImageGesturePolicy {
    static let minScale: CGFloat = 1.0
    static let maxScale: CGFloat = 4.0
    static let doubleTapZoomScale: CGFloat = 2.0
    static let dismissDistanceThreshold: CGFloat = 110
    static let dismissPredictedThreshold: CGFloat = 180

    static func clampedScale(_ rawScale: CGFloat) -> CGFloat {
        min(max(rawScale, 0.8), maxScale)
    }

    static func settledScale(_ rawScale: CGFloat) -> CGFloat {
        min(max(rawScale, minScale), maxScale)
    }

    static func clampedPanOffset(
        _ proposed: CGSize,
        scale: CGFloat,
        contentSize: CGSize = .zero,
        containerSize: CGSize
    ) -> CGSize {
        guard scale > minScale, containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let fitted = (contentSize.width > 0 && contentSize.height > 0) ? contentSize : containerSize
        let maxX = max((fitted.width * scale - containerSize.width) / 2, 0)
        let maxY = max((fitted.height * scale - containerSize.height) / 2, 0)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    static func backdropOpacity(forVerticalDismissOffset offsetY: CGFloat) -> Double {
        let progress = min(max(offsetY / 320, 0), 1)
        return 1.0 - Double(progress) * 0.65
    }

    static func shouldDismissVerticalDrag(
        translation: CGSize,
        predictedEndTranslation: CGSize
    ) -> Bool {
        guard translation.height > 0,
              abs(translation.height) > abs(translation.width) else {
            return false
        }
        return translation.height >= dismissDistanceThreshold
            || predictedEndTranslation.height >= dismissPredictedThreshold
    }
}

struct FullImageView: View {
    let imageURL: URL
    let thumbnailURL: URL?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var scale: CGFloat = FullImageGesturePolicy.minScale
    @State private var lastScale: CGFloat = FullImageGesturePolicy.minScale
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var fittedImageSize: CGSize = .zero
    @State private var isPinching = false
    /// Gesture-scoped offset so gesture cancellation or an overlapping pinch
    /// can never leave the lightbox stuck shifted downward.
    @GestureState private var dismissDragOffsetY: CGFloat = 0

    private var activeDismissOffsetY: CGFloat {
        (scale == FullImageGesturePolicy.minScale && !isPinching) ? dismissDragOffsetY : 0
    }

    var body: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size
            ZStack {
                Color.black
                    .opacity(FullImageGesturePolicy.backdropOpacity(forVerticalDismissOffset: activeDismissOffsetY))
                    .ignoresSafeArea()

                CachedAsyncImage(
                    url: imageURL,
                    thumbnailUrl: thumbnailURL,
                    targetSize: containerSize
                ) { image in
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            fittedImageSize = size
                        }
                        .scaleEffect(scale)
                        .offset(
                            x: panOffset.width,
                            y: panOffset.height + activeDismissOffsetY
                        )
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    isPinching = true
                                    scale = FullImageGesturePolicy.clampedScale(
                                        lastScale * value.magnification
                                    )
                                    panOffset = FullImageGesturePolicy.clampedPanOffset(
                                        lastPanOffset,
                                        scale: scale,
                                        contentSize: fittedImageSize,
                                        containerSize: containerSize
                                    )
                                }
                                .onEnded { _ in
                                    isPinching = false
                                    let targetScale = FullImageGesturePolicy.settledScale(scale)
                                    let targetOffset = FullImageGesturePolicy.clampedPanOffset(
                                        panOffset,
                                        scale: targetScale,
                                        contentSize: fittedImageSize,
                                        containerSize: containerSize
                                    )
                                    withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
                                        scale = targetScale
                                        lastScale = targetScale
                                        panOffset = targetOffset
                                        lastPanOffset = targetOffset
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 8)
                                .onChanged { value in
                                    guard scale > FullImageGesturePolicy.minScale else { return }
                                    let proposed = CGSize(
                                        width: lastPanOffset.width + value.translation.width,
                                        height: lastPanOffset.height + value.translation.height
                                    )
                                    panOffset = FullImageGesturePolicy.clampedPanOffset(
                                        proposed,
                                        scale: scale,
                                        contentSize: fittedImageSize,
                                        containerSize: containerSize
                                    )
                                }
                                .onEnded { _ in
                                    guard scale > FullImageGesturePolicy.minScale else { return }
                                    lastPanOffset = panOffset
                                }
                        )
                } placeholder: {
                    ProgressView()
                        .tint(.white)
                }

                // Close button
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.appTitle)
                                .foregroundColor(.white.opacity(0.8))
                                .padding()
                        }
                        .accessibilityLabel("Close image")
                        .accessibilityIdentifier("full_image.close")
                    }
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            // Double-tap runs exclusively before single-tap on the same target
            // so tap 1 of a zoom double-tap never dismisses the lightbox.
            .gesture(
                TapGesture(count: 2)
                    .onEnded { toggleDoubleTapZoom() }
                    .exclusively(
                        before: TapGesture(count: 1).onEnded {
                            guard scale == FullImageGesturePolicy.minScale,
                                  activeDismissOffsetY == 0 else {
                                return
                            }
                            dismiss()
                        }
                    )
            )
            // Full-viewport vertical dismiss covers letterboxed areas and
            // loading state when unzoomed.
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .updating($dismissDragOffsetY) { value, state, _ in
                        guard scale == FullImageGesturePolicy.minScale, !isPinching else {
                            state = 0
                            return
                        }
                        if state > 0
                            || (value.translation.height > 0
                                && abs(value.translation.height) > abs(value.translation.width)) {
                            state = max(value.translation.height, 0)
                        }
                    }
                    .onEnded { value in
                        guard scale == FullImageGesturePolicy.minScale, !isPinching else { return }
                        if FullImageGesturePolicy.shouldDismissVerticalDrag(
                            translation: value.translation,
                            predictedEndTranslation: value.predictedEndTranslation
                        ) {
                            dismiss()
                        }
                    }
            )
        }
    }

    private func toggleDoubleTapZoom() {
        guard fittedImageSize != .zero else { return }
        withAnimation(AppMotion.respectingReduceMotion(reduceMotion, AppMotion.press)) {
            if scale > FullImageGesturePolicy.minScale {
                scale = FullImageGesturePolicy.minScale
                lastScale = FullImageGesturePolicy.minScale
                panOffset = .zero
                lastPanOffset = .zero
            } else {
                scale = FullImageGesturePolicy.doubleTapZoomScale
                lastScale = FullImageGesturePolicy.doubleTapZoomScale
                panOffset = .zero
                lastPanOffset = .zero
            }
        }
    }
}
