import Foundation

let tests: [TestCase] = [
    .init(name: "TOTP.rfc6238Vectors") { TOTPTests().rfc6238Vectors() },
    .init(name: "TOTP.base32SeedDefaults") { try TOTPTests().base32SeedDefaults() },
    .init(name: "TOTP.otpauthURI") { try TOTPTests().otpauthURI() },
    .init(name: "TOTP.invalidSeeds") { TOTPTests().invalidSeeds() },
    .init(name: "TOTP.secondsRemaining") { TOTPTests().secondsRemaining() },
    .init(name: "TOTP.base32RoundTrip") { TOTPTests().base32RoundTrip() },
    .init(name: "Responder.passwordPromptDetection") { ResponderTests().passwordPromptDetection() },
    .init(name: "Responder.savedPasswordThenTOTP") { await ResponderTests().savedPasswordThenTOTP() },
    .init(name: "Responder.passwordAskedAgainGoesToUser") { await ResponderTests().passwordAskedAgainGoesToUser() },
    .init(name: "Responder.duoMenuVerbatim") { await ResponderTests().duoMenuShownVerbatimAndStripsNothing() },
    .init(name: "Responder.duoAutoAnswerOnlyOnce") { await ResponderTests().duoAutoAnswerOnlyOnce() },
    .init(name: "Responder.manualTOTPStripsWhitespaceAndCancel") { await ResponderTests().manualTOTPStripsWhitespaceAndCancel() },
    .init(name: "Responder.infoOnlyRound") { await ResponderTests().infoOnlyRound() },
    .init(name: "Contrast.bestTextAlwaysMeetsAA") { ContrastTests().bestTextAlwaysMeetsAA() },
    .init(name: "Misc.pathJoinNormalisesToNFC") { MiscTests().pathJoinNormalisesToNFC() },
    .init(name: "Misc.knownHostsLifecycle") { try MiscTests().knownHostsLifecycle() },
    .init(name: "Misc.profileJSONHasNoSecrets") { try MiscTests().profileJSONHasNoSecretsAndDecodesTolerantly() },
    .init(name: "Misc.secretNeverPrints") { MiscTests().secretNeverPrints() },
    .init(name: "Transfer.tenFilesThreeAtATimeKeepMtime") { try await TransferTests().tenFilesRunThreeAtATimeAndKeepMtime() },
    .init(name: "Transfer.folderRecursionDSStoreStamps") { try await TransferTests().folderRecursionSkipsDSStoreAndStampsFolders() },
    .init(name: "Transfer.conflictRenameSkipApplyAll") { try await TransferTests().conflictRenameSkipAndApplyToAll() },
    .init(name: "Transfer.cancelRemovesPartial") { try await TransferTests().cancelRemovesPartialFile() },
    .init(name: "Transfer.pauseResume") { try await TransferTests().pauseThenResumeCompletesIdentically() },
] + extraTests

let filter = CommandLine.arguments.dropFirst().first
let code = await runAll(tests, filter: filter)
exit(code)
