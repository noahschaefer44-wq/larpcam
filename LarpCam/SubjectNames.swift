import Vision

/// Deutsche Namen für die Bildklassen von Vision. Zu allgemeine Klassen werden übersprungen.
enum SubjectNames {
    private static let generic: Set<String> = [
        "outdoor", "indoor", "structure", "material", "textile", "wood_processed", "liquid", "water_body", "sky",
        "people", "adult", "consumer_electronics", "machine", "vehicle", "land", "night_sky", "shelf", "art",
        "container", "conveyance", "housewares", "furniture", "plant", "food", "animal", "mammal", "document",
        "wood_natural", "decoration", "games", "equipment", "tool", "sign", "interior_room", "rocks", "sport"
    ]

    private static let de: [String: String] = [
        "cactus": "Kaktus", "succulent": "Sukkulente", "flower": "Blume", "rose": "Rose", "tulip": "Tulpe", "sunflower": "Sonnenblume",
        "daisy": "Gänseblümchen", "orchid": "Orchidee", "tree": "Baum", "palm_tree": "Palme", "leaf": "Blatt", "grass": "Gras",
        "houseplant": "Zimmerpflanze", "potted_plant": "Topfpflanze", "mushroom": "Pilz", "moss": "Moos", "forest": "Wald",
        "dog": "Hund", "cat": "Katze", "puppy": "Welpe", "kitten": "Kätzchen", "bird": "Vogel", "horse": "Pferd", "cow": "Kuh",
        "sheep": "Schaf", "fish": "Fisch", "butterfly": "Schmetterling", "bee": "Biene", "insect": "Insekt", "rabbit": "Hase",
        "duck": "Ente", "swan": "Schwan", "pigeon": "Taube", "squirrel": "Eichhörnchen",
        "coffee": "Kaffee", "cappuccino": "Cappuccino", "latte": "Latte", "tea": "Tee", "cake": "Kuchen", "pizza": "Pizza",
        "burger": "Burger", "salad": "Salat", "pasta": "Pasta", "sushi": "Sushi", "bread": "Brot", "fruit": "Obst", "apple": "Apfel",
        "banana": "Banane", "orange": "Orange", "strawberry": "Erdbeere", "ice_cream": "Eis", "dessert": "Dessert", "cookie": "Keks",
        "croissant": "Croissant", "wine": "Wein", "beer": "Bier", "cocktail": "Cocktail", "drink": "Getränk", "sandwich": "Sandwich",
        "soup": "Suppe", "breakfast": "Frühstück", "chocolate": "Schokolade", "donut": "Donut", "egg": "Ei", "cheese": "Käse",
        "car": "Auto", "bicycle": "Fahrrad", "motorcycle": "Motorrad", "bus": "Bus", "train": "Zug", "boat": "Boot",
        "airplane": "Flugzeug", "sneaker": "Sneaker", "shoes": "Schuhe", "bag": "Tasche", "watch": "Uhr", "sunglasses": "Sonnenbrille",
        "hat": "Hut", "jacket": "Jacke", "book": "Buch", "laptop": "Laptop", "computer": "Computer", "phone": "Telefon",
        "cellphone": "Telefon", "camera": "Kamera", "headphones": "Kopfhörer", "keyboard": "Tastatur", "guitar": "Gitarre",
        "piano": "Klavier", "lamp": "Lampe", "candle": "Kerze", "chair": "Stuhl", "sofa": "Sofa", "bed": "Bett", "table": "Tisch",
        "window": "Fenster", "door": "Tür", "mirror": "Spiegel", "vase": "Vase", "cup": "Tasse", "mug": "Becher", "bottle": "Flasche",
        "glass": "Glas", "plate": "Teller", "bowl": "Schale", "toy": "Spielzeug", "teddy_bear": "Teddy", "ball": "Ball",
        "building": "Gebäude", "skyscraper": "Hochhaus", "house": "Haus", "church": "Kirche", "bridge": "Brücke", "tower": "Turm",
        "castle": "Burg", "street": "Straße", "road": "Straße", "graffiti": "Graffiti", "fountain": "Brunnen", "statue": "Statue",
        "beach": "Strand", "ocean": "Meer", "sea": "Meer", "lake": "See", "river": "Fluss", "waterfall": "Wasserfall",
        "mountain": "Berg", "snow": "Schnee", "sunset": "Sonnenuntergang", "sunrise": "Sonnenaufgang", "cloud": "Wolken",
        "moon": "Mond", "fireworks": "Feuerwerk", "rainbow": "Regenbogen", "desert": "Wüste", "field": "Feld", "garden": "Garten",
        "park": "Park", "pool": "Pool", "selfie": "Selfie", "portrait": "Porträt", "face": "Gesicht", "hand": "Hand",
        "baby": "Baby", "child": "Kind", "crowd": "Menschenmenge", "concert": "Konzert", "stage": "Bühne", "neon": "Neonlicht",
        "painting": "Gemälde", "poster": "Poster", "screenshot": "Bildschirm", "receipt": "Beleg", "menu": "Speisekarte",
        "map": "Karte", "flag": "Flagge", "clock": "Uhr", "plush": "Plüschtier", "pumpkin": "Kürbis", "christmas_tree": "Weihnachtsbaum"
    ]

    /// Bester spezifischer Name mit ausreichender Sicherheit
    static func best(_ results: [VNClassificationObservation]) -> String? {
        let sorted = results.filter { $0.confidence > 0.12 && !generic.contains($0.identifier) }
            .sorted { $0.confidence > $1.confidence }
        // Bekannte deutsche Namen bevorzugen, wenn sie nah dran sind
        if let top = sorted.first {
            if let hit = sorted.first(where: { de[$0.identifier] != nil && $0.confidence > top.confidence * 0.6 }) {
                return de[hit.identifier]
            }
            return pretty(top.identifier)
        }
        return nil
    }

    private static func pretty(_ id: String) -> String {
        let s = id.replacingOccurrences(of: "_", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
