@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) Agent safety's pure rules: origins, hard-blocked addresses, watch-mode hosts, the words the audit log may
/// hold and strict mode's rule list (`+HardBlocks`, `+Rules`). Moved from `AgentSafetyE2ETests`, whose session, grant
/// and enforcement tests (real tabs and pages) stay in the E2E tier.
@MainActor
final class AgentSafetyUnitTests: AereUnitTestCase {}
