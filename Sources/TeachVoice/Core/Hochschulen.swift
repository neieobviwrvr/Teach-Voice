import Foundation

/// Alle staatlichen und staatlich anerkannten Hochschulen in Deutschland
/// (Quelle: Wikipedia, "Liste der Hochschulen in Deutschland", Stand
/// 30.12.2026). Eine Zeile pro Hochschule: Anzeigename, danach mit "|"
/// getrennt Kurznamen und der offizielle Name.
///
/// Gespeichert wird immer der Anzeigename. Nur so heißt dieselbe Hochschule
/// bei allen gleich ("HNU" und "HS Neu-Ulm" werden zu "Hochschule Neu-Ulm").
///
/// MUSS dieselbe Liste sein wie in `supabase/functions/_shared/hochschulen.ts`,
/// sonst speichern App und Konnektor verschiedene Namen
/// (geprüft in `FolderDetailsTests`).
struct Hochschule: Identifiable, Hashable {
    let name: String
    /// Kurznamen und offizieller Name, nur für die Suche.
    let kurznamen: [String]
    /// Alle Namen in der Form, in der gesucht wird (`normalisiert`).
    private let schluessel: [String]

    private init(zeile: Substring) {
        let namen = zeile.split(separator: "|").map(String.init)
        name = namen[0]
        kurznamen = Array(namen.dropFirst())
        schluessel = namen.map { Hochschule.normalisiert($0) }
    }

    var id: String { name }

    static let alle: [Hochschule] = liste
        .split(separator: "\n")
        .map { Hochschule(zeile: $0) }

    /// `true`, wenn die Eingabe genau ein Name oder Kurzname aus der Liste ist.
    static func istBekannt(_ eingabe: String) -> Bool {
        let gesucht = normalisiert(eingabe)
        return alle.contains { $0.schluessel.contains(gesucht) }
    }

    /// Hochschulen, in denen jedes Wort der Eingabe am Anfang eines Wortes
    /// vorkommt. Genaue Treffer (z.B. "HNU") stehen oben.
    static func suche(_ eingabe: String) -> [Hochschule] {
        let gesucht = normalisiert(eingabe)
        guard !gesucht.isEmpty else { return alle }
        let teile = gesucht.split(separator: " ")

        var genau: [Hochschule] = []
        var weitere: [Hochschule] = []
        for hochschule in alle {
            if hochschule.schluessel.contains(gesucht) {
                genau.append(hochschule)
            } else if hochschule.schluessel.contains(where: { passt($0, zu: teile) }) {
                weitere.append(hochschule)
            }
        }
        return genau + weitere
    }

    private static func passt(_ schluessel: String, zu teile: [Substring]) -> Bool {
        let woerter = schluessel.split(separator: " ")
        return teile.allSatisfy { teil in
            woerter.contains { $0.hasPrefix(teil) }
        }
    }

    private static let abkuerzungen: [String: String] = [
        "uni": "universität",
        "hs": "hochschule",
        "tu": "technische universität",
        "th": "technische hochschule",
        "fh": "fachhochschule",
        "ph": "pädagogische hochschule"
    ]

    /// Kleinschreibung, nur Buchstaben/Ziffern, gängige Abkürzungen ausgeschrieben.
    static func normalisiert(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .map { abkuerzungen[$0] ?? $0 }
            .joined(separator: " ")
    }

    private static let liste = """
    accadis Hochschule Bad Homburg
    AKAD Hochschule Stuttgart
    Akademie der Bildenden Künste München
    Akademie der Bildenden Künste Nürnberg
    Akademie der Polizei Hamburg
    Akkon-Hochschule für Humanwissenschaften
    Alanus Hochschule
    Albert-Ludwigs-Universität Freiburg|Albert-Ludwigs-Universität Freiburg im Breisgau
    Alice Salomon Hochschule Berlin|ASH Berlin
    Allensbach Hochschule
    APOLLON Hochschule der Gesundheitswirtschaft
    Archivschule Marburg – Hochschule für Archivwissenschaft
    Augustana-Hochschule Neuendettelsau
    Bard College Berlin, A Liberal Arts University
    Barenboim-Said Akademie
    Bauhaus-Universität Weimar
    bbw Hochschule
    Bergische Universität Wuppertal
    Berlin International University of Applied Sciences
    Berliner Hochschule für Technik|BHT|Beuth Hochschule
    Berufliche Hochschule Hamburg|BHH|Berufliche Hochschule Hamburg (BHH)
    Brand University of Applied Sciences
    Brandenburgische Technische Universität Cottbus-Senftenberg|BTU|BTU Cottbus
    BSP Business and Law School|BSP Business and Law School – Hochschule für Management und Recht
    Bucerius Law School
    Burg Giebichenstein Kunsthochschule Halle
    Carl von Ossietzky Universität Oldenburg
    CBS International Business School|CBS Köln|CBS International Business School – University of Applied Sciences
    Christian-Albrechts-Universität zu Kiel|CAU
    CODE University of Applied Sciences
    Constructor University
    CVJM-Hochschule Kassel
    Deutsche Hochschule der Polizei
    Deutsche Hochschule für Angewandte Wissenschaften|DHAW|Deutsche Hochschule für Angewandte Wissenschaften (DHAW)
    Deutsche Hochschule für Prävention und Gesundheitsmanagement|Deutsche Hochschule für Prävention und Gesundheitsmanagement GmbH
    Deutsche Sporthochschule Köln|DSHS|Spoho|Spoho Köln
    Deutsche Universität für Verwaltungswissenschaften Speyer
    DHGS Deutsche Hochschule für Gesundheit und Sport
    Digital Business University of Applied Sciences
    DIPLOMA Hochschule
    DIU – Dresden International University|DIU – Dresden International University GmbH
    Duale Hochschule Baden-Württemberg|DHBW
    Duale Hochschule Gera-Eisenach
    Duale Hochschule Schleswig-Holstein|DHSH|Duale Hochschule Schleswig-Holstein (DHSH)
    Eberhard Karls Universität Tübingen
    EBS Universität für Wirtschaft und Recht|EBS
    EBZ Business School|EBZ Business School – University of Applied Sciences
    Ernst-Abbe-Hochschule Jena|EAH Jena|Ernst-Abbe-Hochschule Jena – University of Applied Sciences
    ESMT European School of Management and Technology
    Europa-Universität Flensburg
    Europa-Universität Viadrina Frankfurt (Oder)
    Europäische Fachhochschule|EUFH|Europäische Fachhochschule Rhein/Erft, european university of applied sciences
    Europäische Fernhochschule Hamburg
    Europäische Hochschule für Innovation und Perspektive|EHiP|Europäische Hochschule für Innovation und Perspektive (EHiP)
    Evangelische Hochschule Berlin
    Evangelische Hochschule Bochum
    Evangelische Hochschule Darmstadt
    Evangelische Hochschule Dresden
    Evangelische Hochschule Freiburg
    Evangelische Hochschule für Kirchenmusik
    Evangelische Hochschule für Soziale Arbeit & Diakonie
    Evangelische Hochschule Ludwigsburg
    Evangelische Hochschule Nürnberg|Evangelische Hochschule für angewandte Wissenschaften – Evangelische Fachhochschule Nürnberg
    Evangelische Hochschule Tabor
    Fachhochschule der Diakonie|Fachhochschule der Diakonie – Diaconia – University of Applied Sciences
    Fachhochschule der Verwaltung des Saarlandes
    Fachhochschule der Wirtschaft
    Fachhochschule des Mittelstands|FHM|Fachhochschule des Mittelstands (FHM)
    Fachhochschule Dortmund
    Fachhochschule Dresden
    Fachhochschule Erfurt
    Fachhochschule für die Wirtschaft Hannover
    Fachhochschule für Finanzen des Landes Brandenburg
    Fachhochschule für Interkulturelle Theologie Hermannsburg
    Fachhochschule für öffentliche Verwaltung, Polizei und Rechtspflege des Landes Mecklenburg-Vorpommern
    Fachhochschule für Rechtspflege Nordrhein-Westfalen
    Fachhochschule für Sport und Management Potsdam
    Fachhochschule für Verwaltung und Dienstleistung in Schleswig-Holstein
    Fachhochschule Polizei Sachsen-Anhalt
    Fachhochschule Potsdam
    Fachhochschule Südwestfalen
    Fachhochschule Wedel
    Fachhochschule Westküste|Fachhochschule Westküste, Hochschule für Wirtschaft und Technik
    FernUniversität in Hagen|FernUni Hagen|Fernuniversität in Hagen
    FH Aachen|Fachhochschule Aachen
    FH Münster|Fachhochschule Münster|FH Münster University of Applied Sciences
    Filmuniversität Babelsberg Konrad Wolf
    Fliedner Fachhochschule Düsseldorf
    Folkwang Universität der Künste
    FOM Hochschule für Oekonomie & Management|FOM|FOM Hochschule|FOM Hochschule für Oekonomie & Management – University of Applied Sciences
    Frankfurt School of Finance & Management|Frankfurt School
    Frankfurt University of Applied Sciences|Frankfurt UAS|FRA-UAS|FH Frankfurt
    Freie Hochschule Stuttgart|Freie Hochschule Stuttgart – Seminar für Waldorfpädagogik
    Freie Theologische Hochschule Gießen
    Freie Universität Berlin|FU Berlin
    Friedrich-Alexander-Universität Erlangen-Nürnberg|FAU
    Friedrich-Schiller-Universität Jena|FSU Jena
    Georg-August-Universität Göttingen
    German University of Digital Science|German UDS|German University of Digital Science (German UDS)
    Gisma University of Applied Sciences
    Goethe-Universität Frankfurt am Main|Goethe-Universität|Goethe-Universität Frankfurt|Johann Wolfgang Goethe-Universität Frankfurt am Main
    Gottfried Wilhelm Leibniz Universität Hannover|LUH|Leibniz Universität Hannover
    HafenCity Universität Hamburg|HCU
    Hamburger Fern-Hochschule|HFH|Hamburger Fern-Hochschule, gemeinnützige GmbH
    HAW Hamburg|Hochschule für Angewandte Wissenschaften Hamburg
    HAW Kiel|FH Kiel|Hochschule für Angewandte Wissenschaften Kiel
    HAWK Hochschule für angewandte Wissenschaft und Kunst Hildesheim/Holzminden/Göttingen|HAWK
    Health and Medical University Potsdam
    Health Innovation University of Applied Sciences
    Heinrich-Heine-Universität Düsseldorf|HHU
    Helmut-Schmidt-Universität/Universität der Bundeswehr Hamburg|HSU
    Hertie School
    Hessische Hochschule für Finanzen und Rechtspflege Rotenburg a.d. Fulda
    Hessische Hochschule für öffentliches Management und Sicherheit
    HHL Leipzig Graduate School of Management
    hochschule 21
    Hochschule Aalen|Hochschule Aalen – Technik, Wirtschaft und Gesundheit
    Hochschule Albstadt-Sigmaringen
    Hochschule Anhalt|Hochschule Anhalt – Anhalt University of Applied Sciences
    Hochschule Ansbach|Hochschule für angewandte Wissenschaften Ansbach
    Hochschule Biberach|HBC
    Hochschule Bielefeld|HSBI|FH Bielefeld
    Hochschule Bochum|Hochschule Bochum – University of Applied Sciences
    Hochschule Bonn-Rhein-Sieg|H-BRS|Hochschule Bonn-Rhein-Sieg, University of Applied Sciences
    Hochschule Bremen|HSB
    Hochschule Bremerhaven
    Hochschule Coburg|Hochschule für angewandte Wissenschaften Coburg
    Hochschule Darmstadt|h_da
    Hochschule der Bayerischen Wirtschaft|HDBW|Hochschule der Bayerischen Wirtschaft für angewandte Wissenschaften – HDBW
    Hochschule der bildenden Künste (HBK) Essen
    Hochschule der Bildenden Künste Saar
    Hochschule der Bundesagentur für Arbeit
    Hochschule der Deutschen Bundesbank
    Hochschule der Medien Stuttgart|HdM|HdM Stuttgart
    Hochschule der Polizei des Landes Brandenburg
    Hochschule der Polizei Rheinland-Pfalz
    Hochschule der Sächsischen Polizei|Hochschule der Sächsischen Polizei (FH)
    Hochschule der Wirtschaft für Management
    Hochschule des Bundes für öffentliche Verwaltung
    Hochschule Düsseldorf|HSD Düsseldorf
    Hochschule Emden/Leer
    Hochschule Esslingen
    Hochschule Flensburg
    Hochschule Fresenius
    Hochschule Fresenius Heidelberg
    Hochschule Fulda|Hochschule Fulda – University of Applied Sciences
    Hochschule für angewandtes Management
    Hochschule für Bildende Künste Braunschweig
    Hochschule für Bildende Künste Dresden
    Hochschule für Bildende Künste Hamburg
    Hochschule für Bildende Künste (Städelschule)
    Hochschule für den öffentlichen Dienst in Bayern
    Hochschule für evangelische Kirchenmusik der Evangelisch-Lutherischen Kirche in Bayern
    Hochschule für Fernsehen und Film München
    Hochschule für Finanzen NRW
    Hochschule für Finanzen Rheinland-Pfalz
    Hochschule für Finanzwirtschaft & Management|Hochschule für Finanzwirtschaft & Management GmbH
    Hochschule für Forstwirtschaft Rottenburg
    Hochschule für Gesellschaftsgestaltung
    Hochschule für Gestaltung Offenbach
    Hochschule für Gestaltung Schwäbisch Gmünd
    Hochschule für Grafik und Buchkunst Leipzig
    Hochschule für Jüdische Studien Heidelberg
    Hochschule für Katholische Kirchenmusik und Musikpädagogik
    Hochschule für Kirchenmusik der Diözese Rottenburg-Stuttgart
    Hochschule für Kirchenmusik der Evangelisch-Lutherischen Landeskirche Sachsens
    Hochschule für Kirchenmusik der Evangelischen Kirche von Westfalen
    Hochschule für Kirchenmusik der Evangelischen Landeskirche in Baden
    Hochschule für Kirchenmusik der Evangelischen Landeskirche in Württemberg
    Hochschule für Kommunikation und Gestaltung
    Hochschule für Künste Bremen
    Hochschule für Künste im Sozialen, Ottersberg
    Hochschule für Musik Carl Maria von Weber Dresden
    Hochschule für Musik Detmold
    Hochschule für Musik Franz Liszt Weimar
    Hochschule für Musik Freiburg im Breisgau
    Hochschule für Musik Hanns Eisler Berlin
    Hochschule für Musik Karlsruhe
    Hochschule für Musik Nürnberg
    Hochschule für Musik Saar
    Hochschule für Musik, Theater und Medien Hannover
    Hochschule für Musik und Darstellende Kunst Frankfurt am Main
    Hochschule für Musik und Tanz Köln
    Hochschule für Musik und Theater Felix Mendelssohn Bartholdy Leipzig
    Hochschule für Musik und Theater Hamburg
    Hochschule für Musik und Theater München
    Hochschule für Musik und Theater Rostock
    Hochschule für Musik Würzburg
    Hochschule für nachhaltige Entwicklung Eberswalde|HNEE
    Hochschule für Öffentliche Verwaltung Bremen
    Hochschule für öffentliche Verwaltung Kehl
    Hochschule für öffentliche Verwaltung Rheinland-Pfalz
    Hochschule für öffentliche Verwaltung und Finanzen Ludwigsburg
    Hochschule für öffentliche Verwaltung und Rechtspflege Sachsen|Hochschule für öffentliche Verwaltung und Rechtspflege (FH), Fortbildungszentrum des Freistaates Sachsen
    Hochschule für Philosophie München
    Hochschule für Polizei Baden-Württemberg
    Hochschule für Polizei und öffentliche Verwaltung Nordrhein-Westfalen|HSPV NRW
    Hochschule für Rechtspflege Schwetzingen
    Hochschule für Schauspielkunst Ernst Busch
    Hochschule für soziale Arbeit und Pädagogik
    Hochschule für Technik Stuttgart|HFT Stuttgart
    Hochschule für Technik und Wirtschaft Berlin|HTW Berlin
    Hochschule für Technik und Wirtschaft des Saarlandes|htw saar
    Hochschule für Technik und Wirtschaft Dresden|HTW Dresden|Hochschule für Technik und Wirtschaft Dresden – University of Applied Sciences
    Hochschule für Technik, Wirtschaft und Kultur Leipzig|HTWK|HTWK Leipzig
    Hochschule für Wirtschaft und Gesellschaft Ludwigshafen|HWG|HWG Ludwigshafen
    Hochschule für Wirtschaft und Recht Berlin|HWR|HWR Berlin
    Hochschule für Wirtschaft und Umwelt Nürtingen-Geislingen|HfWU
    Hochschule Furtwangen|HFU|Hochschule Furtwangen – Informatik, Technik, Wirtschaft, Medien, Gesundheit
    Hochschule Geisenheim
    Hochschule Hamm-Lippstadt|HSHL
    Hochschule Hannover
    Hochschule Harz|Hochschule Harz, Hochschule für angewandte Wissenschaften (FH)
    Hochschule Heilbronn|HHN|Hochschule Heilbronn, Technik, Wirtschaft, Informatik
    Hochschule Hof|Hochschule für Angewandte Wissenschaften Hof
    Hochschule Kaiserslautern|Hochschule Kaiserslautern (University of Applied Sciences)
    Hochschule Karlsruhe|HKA|Hochschule Karlsruhe – Technik und Wirtschaft
    Hochschule Kempten|Hochschule für angewandte Wissenschaften Kempten
    Hochschule Koblenz
    Hochschule Konstanz|HTWG|HTWG Konstanz|Hochschule Konstanz Technik, Wirtschaft und Gestaltung
    Hochschule Landshut|Hochschule für angewandte Wissenschaften Landshut
    Hochschule Macromedia
    Hochschule Magdeburg-Stendal
    Hochschule Mainz
    Hochschule Merseburg
    Hochschule Mittweida|Hochschule Mittweida, University of Applied Sciences
    Hochschule München|HM München|Hochschule für angewandte Wissenschaften München
    Hochschule Neu-Ulm|HNU|Hochschule für angewandte Wissenschaften Neu-Ulm
    Hochschule Neubrandenburg|Hochschule Neubrandenburg – University of Applied Sciences
    Hochschule Niederrhein|HSNR
    Hochschule Nordhausen
    Hochschule Offenburg|Hochschule für Technik, Wirtschaft und Medien Offenburg
    Hochschule Osnabrück
    Hochschule Pforzheim|Hochschule Pforzheim – Gestaltung, Technik, Wirtschaft und Recht
    Hochschule Ravensburg-Weingarten|RWU
    Hochschule Reutlingen
    Hochschule Rhein-Waal|Hochschule Rhein-Waal – University of Applied Sciences
    Hochschule RheinMain|HSRM
    Hochschule Ruhr West|HRW|Hochschule Ruhr West – University of Applied Sciences
    Hochschule Schmalkalden
    Hochschule Stralsund
    Hochschule Trier|Hochschule Trier – Trier University of Applied Sciences
    Hochschule Weihenstephan-Triesdorf|HSWT|Hochschule für angewandte Wissenschaften Weihenstephan-Triesdorf
    Hochschule Weserbergland
    Hochschule Wismar|Hochschule Wismar – University of Applied Sciences: Technology, Business and Design
    Hochschule Worms|Hochschule Worms, University of Applied Sciences
    Hochschule Zittau/Görlitz
    HSBA Hamburg School of Business Administration
    HSD Hochschule Döpfer
    Humboldt-Universität zu Berlin|HU Berlin
    International Psychoanalytic University Berlin|IPU Berlin
    International School of Management|ISM
    Internationale Hochschule Liebenzell|IHL|Internationale Hochschule Liebenzell (IHL)
    Internationale Hochschule SDI München|Internationale Hochschule SDI München – Hochschule für angewandte Wissenschaften
    IST-Hochschule für Management
    IU Internationale Hochschule|IU|IUBH
    Jade Hochschule|Jade Hochschule – Wilhelmshaven/Oldenburg/Elsfleth
    Johannes Gutenberg-Universität Mainz|JGU
    Julius-Maximilians-Universität Würzburg|JMU
    Justus-Liebig-Universität Gießen|JLU
    Karlshochschule International University
    Karlsruher Institut für Technologie|KIT|Universität Karlsruhe
    Katholische Hochschule Freiburg
    Katholische Hochschule für Sozialwesen Berlin
    Katholische Hochschule Mainz Catholic|Katholische Hochschule Mainz Catholic University of Applied Sciences
    Katholische Hochschule Nordrhein-Westfalen|katho NRW|Katholische Hochschule Nordrhein-Westfalen – Catholic University of Applied Sciences
    Katholische Stiftungshochschule München
    Katholische Universität Eichstätt-Ingolstadt|KU Eichstätt
    Kirchliche Hochschule Wuppertal/Bethel|Kirchliche Hochschule Wuppertal/Bethel (Hochschule für Kirche und Diakonie)
    Kölner Hochschule für Katholische Theologie|KHKT|Kölner Hochschule für Katholische Theologie (KHKT)
    Kolping Hochschule
    Kommunale Hochschule für Verwaltung in Niedersachsen
    Kühne Logistics University|KLU|Kühne Logistics University – Wissenschaftliche Hochschule für Logistik und Unternehmensführung
    Kunstakademie Düsseldorf
    Kunstakademie Münster, Hochschule für Bildende Künste
    Kunsthochschule Berlin-Weißensee
    Kunsthochschule für Medien Köln
    Leibniz-Fachhochschule
    Leuphana Universität Lüneburg|Leuphana
    Ludwig-Maximilians-Universität München|LMU|LMU München
    Lutherische Theologische Hochschule Oberursel
    Martin-Luther-Universität Halle-Wittenberg|MLU
    media Akademie – Hochschule Stuttgart
    Media University of Applied Sciences
    Mediadesign Hochschule für Design und Informatik
    Medical School Berlin|MSB|Medical School Berlin – Hochschule für Gesundheit und Medizin (MSB)
    Medizinische Hochschule Brandenburg Theodor Fontane
    Medizinische Hochschule Hannover|MHH|Medizinische Hochschule Hannover (MHH)
    Merz Akademie Hochschule für Gestaltung, Kunst und Medien, Stuttgart
    MSH Medical School Hamburg|MSH|MSH Medical School Hamburg – University of Applied Sciences and Medical University
    Munich Business School
    Musikhochschule Lübeck
    Muthesius Kunsthochschule
    NBS Northern Business School|NBS Northern Business School – University of Applied Sciences
    Nordakademie Hochschule der Wirtschaft
    Norddeutsche Akademie für Finanzen und Steuerrecht
    Norddeutsche Hochschule für Rechtspflege – Niedersachsen
    Ostfalia Hochschule für angewandte Wissenschaften|Ostfalia|Hochschule Braunschweig/Wolfenbüttel, Ostfalia Hochschule für angewandte Wissenschaften
    OTH Amberg-Weiden|Ostbayerische Technische Hochschule Amberg-Weiden
    OTH Regensburg|Ostbayerische Technische Hochschule Regensburg
    Otto-Friedrich-Universität Bamberg
    Otto-von-Guericke-Universität Magdeburg|OVGU
    Pädagogische Hochschule Freiburg
    Pädagogische Hochschule Heidelberg
    Pädagogische Hochschule Karlsruhe
    Pädagogische Hochschule Ludwigsburg
    Pädagogische Hochschule Schwäbisch Gmünd
    Pädagogische Hochschule Weingarten
    Palucca Hochschule für Tanz Dresden
    PFH – Private Hochschule Göttingen|PFH
    Philipps-Universität Marburg
    Philosophisch-Theologische Hochschule Münster
    Philosophisch-Theologische Hochschule Sankt Georgen
    Private Hochschule für Wirtschaft und Technik Vechta/Diepholz
    Provadis School of International Management and Technology
    Psychologische Hochschule Berlin|PHB|Psychologische Hochschule Berlin (PHB)
    Quadriga Hochschule Berlin
    Rheinische Friedrich-Wilhelms-Universität Bonn
    Rheinische Hochschule Köln
    Rheinland-Pfälzische Technische Universität Kaiserslautern-Landau|RPTU
    Robert-Schumann-Hochschule Düsseldorf
    Ruhr-Universität Bochum|RUB
    Ruprecht-Karls-Universität Heidelberg
    RWTH Aachen|RWTH|Rheinisch-Westfälische Technische Hochschule Aachen
    SRH Berlin University of Applied Sciences
    SRH Fernhochschule – The Mobile University
    SRH Hochschule für Gesundheit
    SRH Hochschule Heidelberg
    SRH Hochschule in Nordrhein-Westfalen
    SRH Wilhelm Löhe Hochschule
    Staatliche Akademie der Bildenden Künste Karlsruhe
    Staatliche Akademie der Bildenden Künste Stuttgart
    Staatliche Hochschule für Gestaltung Karlsruhe
    Staatliche Hochschule für Musik Trossingen
    Staatliche Hochschule für Musik und Darstellende Kunst Mannheim
    Staatliche Hochschule für Musik und Darstellende Kunst Stuttgart
    Steinbeis Hochschule
    Stiftung Tierärztliche Hochschule Hannover|TiHo|TiHo Hannover
    Technische Hochschule Aschaffenburg
    Technische Hochschule Augsburg
    Technische Hochschule Bingen
    Technische Hochschule Brandenburg
    Technische Hochschule Deggendorf|THD
    Technische Hochschule Georg Agricola
    Technische Hochschule Ingolstadt|THI
    Technische Hochschule Köln|FH Köln
    Technische Hochschule Lübeck
    Technische Hochschule Mannheim
    Technische Hochschule Mittelhessen|THM|Technische Hochschule Mittelhessen – THM
    Technische Hochschule Nürnberg Georg Simon Ohm|TH Nürnberg|Ohm Nürnberg
    Technische Hochschule Ostwestfalen-Lippe|TH OWL
    Technische Hochschule Rosenheim
    Technische Hochschule Ulm|THU|Hochschule Ulm
    Technische Hochschule Wildau
    Technische Hochschule Würzburg-Schweinfurt|THWS|FHWS|Technische Hochschule Würzburg-Schweinfurt (THWS)
    Technische Universität Bergakademie Freiberg
    Technische Universität Berlin
    Technische Universität Braunschweig|Technische Universität Carolo-Wilhelmina zu Braunschweig
    Technische Universität Chemnitz
    Technische Universität Clausthal
    Technische Universität Darmstadt
    Technische Universität Dortmund
    Technische Universität Dresden
    Technische Universität Hamburg|TUHH
    Technische Universität Ilmenau
    Technische Universität München|TUM
    Technische Universität Nürnberg
    Theologische Fakultät Fulda
    Theologische Fakultät Paderborn
    Theologische Fakultät Trier
    Theologische Hochschule Elstal
    Theologische Hochschule Friedensau
    Theologische Hochschule Reutlingen
    Theologisches Seminar Ewersbach
    Thüringer Fachhochschule für öffentliche Verwaltung
    Touro University Berlin
    Ukrainische Freie Universität
    Universität Augsburg
    Universität Bayreuth
    Universität Bielefeld
    Universität Bremen
    Universität der Bundeswehr München|UniBw München
    Universität der Künste Berlin|UdK|UdK Berlin
    Universität des Saarlandes|UdS|Universität Saarbrücken
    Universität Duisburg-Essen|UDE
    Universität Erfurt
    Universität Greifswald
    Universität Hamburg|UHH
    Universität Hildesheim
    Universität Hohenheim
    Universität Kassel
    Universität Koblenz
    Universität Konstanz
    Universität Leipzig
    Universität Mannheim
    Universität Münster|WWU|WWU Münster|Westfälische Wilhelms-Universität Münster
    Universität Osnabrück
    Universität Paderborn
    Universität Passau
    Universität Potsdam
    Universität Regensburg
    Universität Rostock
    Universität Siegen
    Universität Stuttgart
    Universität Trier
    Universität Ulm
    Universität Vechta
    Universität Witten/Herdecke
    Universität zu Köln
    Universität zu Lübeck
    University of Europe for Applied Sciences
    University of Labour
    Victoria – Internationale Hochschule
    Vinzenz Pallotti University
    VWA-Hochschule für berufsbegleitendes Studium
    Westfälische Hochschule|W-HS|Westfälische Hochschule Gelsenkirchen, Bocholt, Recklinghausen
    Westsächsische Hochschule Zwickau|WHZ
    WHU – Otto Beisheim School of Management|WHU
    Wilhelm Büchner Hochschule – Private Fernhochschule Darmstadt
    XU Exponential University of Applied Sciences
    Zeppelin Universität|ZU|Zeppelin Universität – Hochschule zwischen Wirtschaft, Kultur und Politik
    École supérieure de commerce de Paris
    """
}
