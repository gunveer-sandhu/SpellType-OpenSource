/// Content-free ModelRuntime facts describing how caller-authorized serialized
/// prompt variants interacted with the loaded model's positional capacity.
///
/// The enum keeps selection and rejection mutually exclusive. These facts are
/// independent of generation success so cancellation and generation failures
/// do not erase the prompt-capacity decision that already occurred.
public enum InferencePromptCapacityFacts:
    Sendable,
    Equatable
{
    public enum CapacitySource:
        String,
        Sendable,
        Equatable
    {
        case submittedPrompt
        case callerAuthorizedFallback
    }

    public struct Selection:
        Sendable,
        Equatable
    {
        /// Nil when the submitted UTF-8 bytes exceeded the tokenizer-derived
        /// upper bound before tokenization.
        public let submittedPromptTokenCount: Int?
        public let capacitySource: CapacitySource
        public let selectedVariantTokenCount: Int
        public let modelPromptTokenCount: Int
        public let reservedGenerationTokenCount: Int
        public let maximumContextTokenCount: Int
        public let rejectedLargerVariantCount: Int

        public var discardedSubmittedPromptPrefix: Bool {
            capacitySource ==
                .callerAuthorizedFallback
        }

        init(
            submittedPromptTokenCount: Int?,
            capacitySource: CapacitySource,
            selectedVariantTokenCount: Int,
            modelPromptTokenCount: Int,
            reservedGenerationTokenCount: Int,
            maximumContextTokenCount: Int,
            rejectedLargerVariantCount: Int
        ) {
            self.submittedPromptTokenCount =
                submittedPromptTokenCount
            self.capacitySource = capacitySource
            self.selectedVariantTokenCount =
                selectedVariantTokenCount
            self.modelPromptTokenCount =
                modelPromptTokenCount
            self.reservedGenerationTokenCount =
                reservedGenerationTokenCount
            self.maximumContextTokenCount =
                maximumContextTokenCount
            self.rejectedLargerVariantCount =
                rejectedLargerVariantCount
        }
    }

    public struct Rejection:
        Sendable,
        Equatable
    {
        public let submittedPromptTokenCount: Int?
        public let submittedPromptExceededPreTokenizationByteCeiling:
            Bool
        public let authorizedVariantCount: Int
        public let tokenizedVariantCount: Int
        public let preTokenizationRejectedVariantCount: Int
        public let smallestMeasuredModelPromptTokenCount: Int?
        public let largestReservedGenerationTokenCount: Int?
        public let maximumContextTokenCount: Int

        init(
            submittedPromptTokenCount: Int?,
            submittedPromptExceededPreTokenizationByteCeiling:
                Bool,
            authorizedVariantCount: Int,
            tokenizedVariantCount: Int,
            preTokenizationRejectedVariantCount: Int,
            smallestMeasuredModelPromptTokenCount: Int?,
            largestReservedGenerationTokenCount: Int?,
            maximumContextTokenCount: Int
        ) {
            self.submittedPromptTokenCount =
                submittedPromptTokenCount
            self.submittedPromptExceededPreTokenizationByteCeiling =
                submittedPromptExceededPreTokenizationByteCeiling
            self.authorizedVariantCount =
                authorizedVariantCount
            self.tokenizedVariantCount =
                tokenizedVariantCount
            self.preTokenizationRejectedVariantCount =
                preTokenizationRejectedVariantCount
            self.smallestMeasuredModelPromptTokenCount =
                smallestMeasuredModelPromptTokenCount
            self.largestReservedGenerationTokenCount =
                largestReservedGenerationTokenCount
            self.maximumContextTokenCount =
                maximumContextTokenCount
        }
    }

    case selected(Selection)
    case rejected(Rejection)
}
