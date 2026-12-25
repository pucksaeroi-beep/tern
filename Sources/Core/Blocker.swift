import Foundation

/// Tern's own short list of ad and tracker hosts, turned into WebKit content rules. WebKit compiles them once and drops matching
/// requests itself, so a page never waits for them. Only third-party requests are blocked: a company's own site always works.
public enum BlockRules {
    /// Ad networks, exchanges, analytics and session recorders. Left out on purpose, because pages stop working without them:
    /// consent dialogs, A/B testing that hides the page until it loads, video ad SDKs that players wait for, error reporting.
    public static let hosts: [String] = """
    doubleclick.net googlesyndication.com googleadservices.com googletagservices.com googletagmanager.com google-analytics.com
    adservice.google.com app-measurement.com 2mdn.net
    amazon-adsystem.com assoc-amazon.com adsystem.com
    adnxs.com adnxs-simple.com adsrvr.org criteo.com criteo.net rubiconproject.com pubmatic.com openx.net casalemedia.com
    indexww.com 3lift.com sharethrough.com smartadserver.com sascdn.com bidswitch.net contextweb.com lijit.com sovrn.com
    33across.com gumgum.com teads.tv yieldmo.com districtm.io media.net spotxchange.com spotx.tv springserve.com tremorhub.com
    advertising.com adtechus.com adform.net adformdsp.net adition.com yieldlab.net improvedigital.com 360yield.com emxdgt.com
    rhythmone.com 1rx.io onetag-sys.com richaudience.com seedtag.com smaato.net inmobi.com mopub.com applovin.com unityads.unity3d.com
    vungle.com ironsrc.com supersonicads.com admixer.net adkernel.com adtelligent.com betweendigital.com bidmachine.io
    loopme.me undertone.com zemanta.com nativo.com triplelift.com connatix.com primis.tech ex.co vidoomy.com aniview.com
    taboola.com outbrain.com outbrainimg.com revcontent.com mgid.com adskeeper.com content.ad dable.io popin.cc
    popads.net popcash.net propellerads.com propellerclick.com adsterra.com exoclick.com exosrv.com juicyads.com trafficjunky.net
    hilltopads.net clickadu.com onclickads.net onclickalgo.com adcash.com highperformanceformat.com a-ads.com monetag.com
    buysellads.com buysellads.net carbonads.com carbonads.net
    scorecardresearch.com quantserve.com quantcount.com imrworldwide.com chartbeat.com chartbeat.net comscore.com
    hotjar.com hotjar.io mouseflow.com fullstory.com crazyegg.com luckyorange.com luckyorange.net inspectlet.com smartlook.com
    clarity.ms sessioncam.com clicktale.net contentsquare.net quantummetric.com
    mixpanel.com mxpnl.com amplitude.com heapanalytics.com kissmetrics.com segment.io statcounter.com histats.com
    mc.yandex.ru an.yandex.ru top-fwz1.mail.ru truehits.net truehits.in.th
    bat.bing.com ads.linkedin.com px.ads.linkedin.com snap.licdn.com static.ads-twitter.com ads-twitter.com analytics.twitter.com
    ads.pinterest.com ct.pinterest.com analytics.tiktok.com ads.tiktok.com sc-static.net tr.snapchat.com ads.reddit.com
    events.redditmedia.com alb.reddit.com q.quora.com
    bluekai.com bkrtx.com krxd.net demdex.net everesttech.net omtrdc.net 2o7.net agkn.com adsymptotic.com rlcdn.com liveramp.com
    tapad.com crwdcntrl.net exelator.com eyeota.net mathtag.com turn.com w55c.net bidr.io simpli.fi dotomi.com ml314.com
    id5-sync.com intentiq.com liadm.com lotame.com permutive.com pippio.com zeotap.com adsafeprotected.com doubleverify.com
    moatads.com moatpixel.com serving-sys.com flashtalking.com innovid.com sizmek.com
    tiqcdn.com branch.io appsflyer.com adjust.com kochava.com singular.net
    parsely.com sail-horizon.com permutive.app viafoura.net adroll.com perfectaudience.com steelhousemedia.com
    yieldoptimizer.com zedo.com tribalfusion.com undertone.net valueclick.com adblade.com adhese.com
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }

    /// Parts of sites that are otherwise needed (Facebook sign-in lives next to Facebook's tracking pixel).
    static let paths = ["^https?://connect\\.facebook\\.net/.*/fbevents\\.js", "^https?://([^/]+\\.)?facebook\\.com/tr[/?]"]

    /// Empty boxes that ads would have filled.
    static let boxes = ["ins.adsbygoogle", "[id^=\"google_ads_iframe\"]", "[id^=\"div-gpt-ad\"]", "amp-ad", "[id^=\"taboola-\"]", ".OUTBRAIN", "iframe[src*=\"doubleclick.net\"]", "iframe[src*=\"googlesyndication.com\"]"]

    /// Where people manage ads or read their analytics, and sites that refuse to play when their ads fail. Nothing is blocked there.
    public static let untouched = ["ads.google.com", "adsense.google.com", "admob.google.com", "apps.admob.com", "admanager.google.com", "analytics.google.com",
                                   "tagmanager.google.com", "marketingplatform.google.com", "youtube.com", "business.facebook.com", "adsmanager.facebook.com",
                                   "ads.tiktok.com", "ads.twitter.com", "ads.x.com", "ads.pinterest.com", "clarity.microsoft.com"]

    static func filter(_ host: String) -> String { "^https?://([^/:]+\\.)?" + host.replacingOccurrences(of: ".", with: "\\.") + "[:/]" }

    public static let json: String = {
        func rule(_ trigger: [String: Any], _ action: [String: Any]) -> [String: Any] { ["trigger": trigger, "action": action] }
        var out = (hosts.map(filter) + paths).map { rule(["url-filter": $0, "load-type": ["third-party"]], ["type": "block"]) }
        out.append(rule(["url-filter": "^https?://"], ["type": "css-display-none", "selector": boxes.joined(separator: ", ")]))
        out.append(rule(["url-filter": ".*", "if-domain": untouched.map { "*" + $0 }], ["type": "ignore-previous-rules"]))
        return (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }()

    /// Changes whenever the rules do, so WebKit's compiled copy is rebuilt only then.
    public static let identifier: String = {
        var h: UInt64 = 14695981039346656037
        for b in json.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return "tern-" + String(h, radix: 16)
    }()

    /// The per-site switch is remembered under this name.
    public static func site(_ host: String) -> String { HostMatch.normalize(host) }
}
