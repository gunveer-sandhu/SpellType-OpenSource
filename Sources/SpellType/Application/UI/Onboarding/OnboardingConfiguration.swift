import CoreGraphics

public enum OnboardingConfiguration {
    public static let permissionPollIntervalSeconds: Double = 0.5
    public static let windowWidth: CGFloat = 780
    public static let windowHeight: CGFloat = 600
    public static let minWindowSize: CGFloat = 550
    public static let autoAdvanceDelayNanoseconds: UInt64 = 1_200_000_000

    #if DEBUG
    public static let debugInitialStepDefaultsKey = "SpellType.debug.onboardingInitialStep"
    #endif
}
