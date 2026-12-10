@testable import Aere_Browser
import Foundation

/// (Reading round 2026-12-10) Invented pages for Listen to Page: an article surrounded by page furniture (navigation,
/// a header menu, a fixed cookie bar, an aside, a share bar, hidden and screen-reader-only text, a footer). Every
/// furniture string carries an upper-case marker the tests look for in what was spoken.
enum ListenToPageFixtures {
    static let title = "The Lighthouse Keeper"
    static let heading = "The last keeper"
    static let item = "She wrote down the weather each morning at six."

    static let p1 = ["The lighthouse stood at the edge of the northern cliffs for two hundred years.",
                     "Every night its keeper climbed the stairs to light the lamp."]
    static let p2 = ["Ships passing in the dark counted on that steady beam to find the harbour.",
                     "Storms came often, but the light never failed them."]
    static let p3 = ["Mara took over the lighthouse when her father grew too old for the stairs.",
                     "She kept a logbook of every ship that passed the point."]
    static let p4 = ["When the lamp was finally automated, Mara stayed on as a guide.",
                     "Visitors still ask her about the winter of the great storm."]

    /// What a listener hears, in order: the title, then each block's sentences.
    static let expectedSentences = [title] + p1 + p2 + [heading] + p3 + [item] + p4
    /// Paragraph starts (sentence indexes) for the skip buttons: title, p1, p2, heading, p3, item, p4.
    static let paragraphStarts = [0, 1, 3, 5, 6, 8, 9]

    static let furnitureMarkers = ["NAVTEXT", "HEADERNAV", "COOKIEBAR", "ASIDETEXT", "SHAREBAR", "HIDDENTEXT", "SRONLY",
                                   "FOOTERTEXT", "By Ada North", "Accept all", "CRUMBNAV"]

    static func article(lang: String = "en", nextHref: String = "/listen/other") -> String {
        """
        <!doctype html><html lang="\(lang)"><head><meta charset="utf-8"><title>\(title)</title>
        <style>
          .sr-only { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); }
          .cookie-bar { position: fixed; left: 0; right: 0; bottom: 0; height: 90px; background: #eee; z-index: 9; }
          body { font: 16px Georgia; margin: 0 40px 120px; }
        </style></head>
        <body>
        <nav><a id="next" href="\(nextHref)">Next story</a> <a href="/">Home</a> NAVTEXT sections and menus.</nav>
        <header><nav>HEADERNAV World Politics Sport</nav></header>
        <main><article>
          <p class="slug-line"><a href="/">CRUMBNAV News</a> &gt; <a href="/coast">Coast</a></p>
          <h1>\(title)</h1>
          <p class="byline">By Ada North</p>
          <p>\(p1.joined(separator: " "))</p>
          <p style="display:none">HIDDENTEXT should never be read aloud by anyone.</p>
          <aside><p>ASIDETEXT Related stories you might like to read next.</p></aside>
          <p>\(p2.joined(separator: " "))</p>
          <div class="share-bar"><p>SHAREBAR Share this story with your friends.</p></div>
          <h2>\(heading)</h2>
          <p>\(p3[0]) <span class="sr-only">SRONLY screen reader note.</span>\(p3[1])</p>
          <ul><li>\(item)</li></ul>
          <p>\(p4.joined(separator: " "))</p>
        </article></main>
        <footer><p>FOOTERTEXT Copyright and contact links.</p></footer>
        <div class="cookie-bar"><p>COOKIEBAR We use cookies to make this site work.</p><button>Accept all</button></div>
        </body></html>
        """
    }

    static let other = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Another story</title></head>
    <body><article><h1>Another story</h1><p>This is a different page with other words on it entirely.</p></article></body></html>
    """

    static let french = """
    <!doctype html><html lang="fr"><head><meta charset="utf-8"><title>Le gardien du phare</title></head>
    <body><nav>NAVTEXT Accueil</nav><article><h1>Le gardien du phare</h1>
    <p>Le phare se dressait au bord des falaises du nord depuis deux cents ans. Chaque nuit, son gardien montait l'escalier pour allumer la lampe.</p>
    <p>Les navires qui passaient dans la nuit comptaient sur ce faisceau régulier pour trouver le port. Les tempêtes étaient fréquentes, mais la lumière ne les a jamais trahis.</p>
    <p>Mara a repris le phare quand son père est devenu trop vieux pour l'escalier. Elle tenait un journal de chaque navire qui passait la pointe.</p>
    </article></body></html>
    """

    /// About `paragraphs` × 100 characters of article (200 KB at 2,000), plus one paragraph without punctuation.
    static func long(paragraphs: Int, wall: Bool = false) -> String {
        var body = ""
        body.reserveCapacity(paragraphs * 120)
        for index in 0..<paragraphs {
            body += "<p>Paragraph number \(index) begins the thought here. It closes the thought with a few more words.</p>\n"
        }
        if wall {
            body += "<p>" + (0..<900).map { "word\($0)" }.joined(separator: " ") + "</p>"
        }
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Long read</title></head>
        <body><nav>NAVTEXT</nav><article><h1>Long read</h1>\(body)</article><footer>FOOTERTEXT</footer></body></html>
        """
    }

    /// A page with no prose at all (nothing worth reading but a few words in a nav).
    static let empty = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Empty</title></head>
    <body><nav>NAVTEXT</nav><form><input value="typed secret"></form></body></html>
    """
}
