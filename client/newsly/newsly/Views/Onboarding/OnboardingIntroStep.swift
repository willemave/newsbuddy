import SwiftUI

/// The welcome remains interactive until the user chooses to personalize or skip.
struct OnboardingIntroStep: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let viewModel: OnboardingViewModel
    let logoNamespace: Namespace.ID

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    Spacer(minLength: 0)
                    InteractiveLogoView()
                        .frame(height: min(300, max(200, proxy.size.height * 0.40)))
                        .matchedGeometryEffect(id: "welcomeBuddy", in: logoNamespace)

                    VStack(spacing: 10) {
                        Text("I’m your news buddy")
                            .font(.appDisplay)
                            .foregroundStyle(Color.onSurface)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("onboarding.intro.screen")
                        Text("Tell me what you read and I’ll find sources to match.")
                            .font(.appBody)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                    }
                    .padding(.horizontal, Spacing.appHorizontalMargin)

                    if !reduceMotion {
                        Text("Give me a spin")
                            .font(.appCaption)
                            .foregroundStyle(Color.onSurfaceTertiary)
                    }
                    Spacer(minLength: 0)

                    VStack(spacing: 8) {
                        if let error = viewModel.errorMessage {
                            onboardingErrorLine(error)
                                .padding(.bottom, 4)
                        }

                        EditorialSheetPrimaryButton(
                            title: "Personalize",
                            disabled: viewModel.isLoading,
                            accessibilityIdentifier: "onboarding.choice.personalized"
                        ) {
                            viewModel.startPersonalized()
                        }

                        Button("Skip for now") {
                            viewModel.chooseDefaults()
                        }
                        .font(.appBody.weight(.medium))
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .buttonStyle(OnboardingTextButtonStyle())
                        .accessibilityIdentifier("onboarding.choice.skip")
                    }
                    .padding(.horizontal, Spacing.appHorizontalMargin)
                    .padding(.bottom, 16)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: proxy.size.height)
            }
            .scrollIndicators(.hidden)
        }
    }
}
