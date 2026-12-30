import PhysicalDesignInterchange

/// The format of an export with the values that only this format needs.
public enum ExportParameters: Sendable, Hashable, Codable {
    case def
    /// A layout stream with the stream layers and the assets that contain the cell layouts.
    case stream(StreamWriter.Format, layers: [StreamWriter.LayerMapping], layouts: [String])

    private enum CodingKeys: String, CodingKey { case format, layers, layouts }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let name = try values.decode(String.self, forKey: .format)
        if name == "def" {
            self = .def
        } else if let format = StreamWriter.Format(rawValue: name) {
            self = .stream(format, layers: try values.decode([StreamWriter.LayerMapping].self, forKey: .layers),
                           layouts: try values.decode([String].self, forKey: .layouts))
        } else {
            throw DecodingError.dataCorruptedError(forKey: .format, in: values, debugDescription: "The format is def, gdsii or oasis.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .def: try values.encode("def", forKey: .format)
        case .stream(let format, let layers, let layouts):
            try values.encode(format.rawValue, forKey: .format)
            try values.encode(layers, forKey: .layers)
            try values.encode(layouts, forKey: .layouts)
        }
    }
}
