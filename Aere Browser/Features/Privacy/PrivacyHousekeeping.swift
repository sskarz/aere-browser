//
//  PrivacyHousekeeping.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) What the privacy features forget when the user forgets things. The Workspace and the
//  app controller (shell / Lead) call these after their own work:
//  • "Forget This Site" deletes the site's `site_settings` row, so its privacy answers go too (Safari forgets a site's
//    settings as well); the in-memory answers are re-read from the store. Clear Browsing Data keeps them.
//  • Clear Browsing Data also forgets the session's HTTPS-First fallbacks (hosts that fell back to http).
//  • A deleted profile, or a closed incognito window's profile, drops its answers and fallbacks.
//  • (2026-12-10 round 2) Pop-up answers: Forget This Site and a gone profile drop them. Privacy Report: Clear Browsing
//    Data drops the profile's report for its range (whole days, 2026-12-13), Forget This Site the site's rows only, a
//    gone profile its pending counts.
//  • (Bundle fixes 2026-12-13) HSTS hosts (`StrictTransportHosts`): Forget This Site drops the site's, Clear Browsing
//    Data the range's, a gone profile all of its own.
//

import Foundation

@MainActor
enum PrivacyHousekeeping {
    /// After "Forget This Site" for `host` in `profileID` deleted its rows.
    static func siteForgotten(host: String, profileID: UUID) {
        HTTPSUpgradePolicy.forgetFallbacks(profileID: profileID, host: host)
        reloadAnswers()
        // (2026-12-10 round 2) The site's pop-up answers and its Privacy Report rows (as the page or the tracker).
        PopupSiteSettings.current.forgetSite(host, profileID: profileID)
        PrivacyReportRecorder.shared.forgetSite(host, profileID: profileID)
        // (Bundle fixes 2026-12-13) What the site said about always being visited securely (HSTS).
        StrictTransportHosts.current.forgetSite(host, profileID: profileID)
        OpenedNameAddresses.forgetSite(host, profileID: profileID)  // (Decisions 2026-12-13)
    }

    /// After Clear Browsing Data in `profileID` (nil: every profile), for the range from `since` (nil: everything).
    static func browsingDataCleared(profileID: UUID?, since: Date? = nil) {
        HTTPSUpgradePolicy.forgetFallbacks(profileID: profileID, host: nil)
        reloadAnswers()
        // (2026-12-10 round 2) The Privacy Report is a record of the sites visited: it goes with the history / site
        // data. Pop-up answers stay, like Safari's per-website settings.
        // (Polish 2026-12-13) Only the range's days go; before, any range emptied the whole 30-day report.
        PrivacyReportRecorder.shared.clear(profileID: profileID, since: since)
        // (Bundle fixes 2026-12-13) The HSTS hosts recorded in the range (a record of sites visited, like Chrome's).
        StrictTransportHosts.current.clear(profileID: profileID, since: since)
    }

    /// A profile was deleted, or an incognito window's profile ended.
    static func profileRemoved(_ profileID: UUID) {
        HTTPSUpgradePolicy.forgetFallbacks(profileID: profileID, host: nil)
        PrivacySiteSettings.current?.forgetProfile(profileID)
        PopupSiteSettings.current.forgetProfile(profileID)
        PrivacyReportRecorder.shared.forgetProfile(profileID)
        StrictTransportHosts.current.forgetProfile(profileID)  // (Bundle fixes 2026-12-13)
        OpenedNameAddresses.forgetProfile(profileID)  // (Decisions 2026-12-13)
        AereSettings.shared.forgetDevModeAnswers(profileID: profileID)
    }

    private static func reloadAnswers() {
        guard let settings = PrivacySiteSettings.current else { return }
        Task { await settings.reload() }
    }
}

extension HTTPSUpgradePolicy {
    /// Forgets the hosts that fell back to http: of one profile (nil: all), one host and its subdomains (nil: all).
    static func forgetFallbacks(profileID: UUID?, host: String?) {
        let profiles = profileID.map { [$0] } ?? Array(fellBackHostsByProfile.keys)
        for profile in profiles {
            guard let host = host?.lowercased() else {
                replaceFallbacks([], profileID: profile)
                continue
            }
            let kept = fallbackHosts(profileID: profile).filter { authority in
                let name = authority.split(separator: ":").first.map(String.init) ?? authority
                return !SiteIdentity.host(name, isWithin: host)
            }
            replaceFallbacks(kept, profileID: profile)
        }
    }
}
