import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

/// The save-time validators and the visible player must resolve the same
/// input and order of operations. The cache key includes the descriptor.
enum FifthImageFilters {
    typealias Layer = ScriptMachine.StaticImageLayer

    /// Six additional literal presets, all using the same three black
    /// stops and normal blend at full opacity. The zero-stop K05 case keeps
    /// its separate, verified tile layout. No arbitrary filter expressions.
    static func verticalStops(_ descriptor: String) -> (middle:Int,end:Int)? {
        guard descriptor.utf8.count <= 128 else { return nil }
        let parts = descriptor.split(separator:",",omittingEmptySubsequences:false)
        guard parts.count == 13, let middle = Int(parts[9]), let end = Int(parts[10]),
              descriptor == "goverlay,vertical,255,$000000,255,$000000,0,$000000,0,\(middle),\(end),normal,255" else {
            return nil
        }
        switch (middle,end) {
        case (0,33),(5,36),(5,69),(15,100),(72,91),(80,100): return (middle,end)
        default: return nil
        }
    }

    /// Candidate projection of the V11 vertical coordinates (0x55f870),
    /// two 128-entry color ramps (0x55fa84) and normal blend (0x55dd64).
    /// Apply to the decoded layer before its parent transform. Keep alpha.
    private static func gradient(_ data:Data, source:ScriptLocation, middle:Int, end:Int) throws -> CGImage {
        guard source.byteOffset == 0, source.byteLength == data.count,
              source.rangeSHA256 == source.sourceSHA256, data.sha256Hex == source.sourceSHA256,
              ["DPNG","PNG"].contains(InventoryScanner.signature(data)) else {
            throw ResourceError.rejected("fifth_gradient_source")
        }
        let original = try ResourceImage.decode(data).image
        let w = original.width, h = original.height
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard (1...4096).contains(w), (100...4096).contains(h), w*h <= 4_194_304,
              let space = CGColorSpace(name:CGColorSpace.sRGB),
              let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                    space:space,bitmapInfo:format), let address = context.data else {
            throw ResourceError.rejected("fifth_gradient_surface")
        }
        context.setBlendMode(.copy)
        context.draw(original,in:CGRect(x:0,y:0,width:w,height:h))
        let first = h * max(1,middle) / 100
        let last = h * end / 100
        guard first < last, last <= h else { throw ResourceError.rejected("fifth_gradient_coordinates") }
        let pixels = address.assumingMemoryBound(to:UInt8.self)
        for y in 0..<last {
            let index = y < first ? 0 : 127 * (y-first) / (last-first)
            let position = (index * 1024) / 127
            let opacity = 255 - (position*255 >> 10)
            let gain = 128 - ((opacity+1) >> 1)
            for column in 0..<w {
                let base = (y*w + column)*4
                for c in 0..<3 { pixels[base+c] = UInt8((Int(pixels[base+c])*gain)>>7) }
            }
        }
        guard let frame = context.makeImage() else { throw ResourceError.rejected("fifth_gradient_raster") }
        return frame
    }

    static func portrait(_ layer: Layer) throws -> String? {
        guard !layer.filterOverrides.isEmpty else { return nil }
        if K07SepiaFilterProfile.binding(container:layer.resource,member:layer.selectedMember,
                bindings:layer.boundTextureLocations,names:layer.boundTextureNames,filters:layer.filterOverrides) != nil {
            return K07SepiaFilterProfile.descriptor
        }
        if layer.filterOverrides.count == 1, let raw = layer.filterOverrides[0],
           layer.boundTextureLocations.count == 1, let image = layer.boundTextureLocations[0],
           layer.resource.sourceSHA256 == ImageGradientOverlayCandidate.containerSHA256,
           layer.resource.rangeSHA256 == layer.resource.sourceSHA256, layer.resource.byteOffset == 0,
           layer.boundTextureNames[0]?.isEmpty == false, image.rangeSHA256 == image.sourceSHA256,
           image.byteOffset == 0, image.byteLength > 0 {
            let filter = raw.hasSuffix("\\") ? String(raw.dropLast()) : raw
            // K06 and M retain a terminated imgfilterbase when replacing
            // the portrait texture. K13 uses an ordinary blur on slot zero.
            if layer.resource.sourceFile == "data4.pack/立ち絵/motion/motion_basicset.b",
               layer.resource.byteLength == 34183, layer.boundTextureNames.count == 1,
               isPortraitBitmap(image), isPortraitPreset(filter) {
                return filter
            }
            if ImageGradientOverlayCandidate.matches(container:layer.resource,descriptor:filter,slot:0,
                    bound:image,name:layer.boundTextureNames[0]) || verticalStops(filter) != nil {
                return filter
            }
        }
        if FifthRoute.selected != nil {
            FifthRoute.record("unsupportedFilter",["source":layer.resource.sourceSHA256,
                "image":layer.boundTextureLocations[0]?.sourceSHA256 ?? "","member":layer.selectedMember ?? -1,
                "slots":layer.filterOverrides.keys.sorted(),"descriptors":layer.filterOverrides.values.map {
                    Data($0.utf8).sha256Hex
                }])
        }
        throw ResourceError.rejected("fifth_portrait_filter_binding")
    }

    private static func isPortraitBitmap(_ source: ScriptLocation) -> Bool {
        source.sourceFile.hasPrefix("data4.pack/立ち絵/") && source.sourceFile.hasSuffix(".png") &&
        source.byteOffset == 0 && source.sourceSHA256 == source.rangeSHA256 &&
        (1...16 * 1024 * 1024).contains(source.byteLength)
    }

    private static func isPortraitPreset(_ preset: String) -> Bool {
        preset == K07SepiaFilterProfile.descriptor || preset == "blur,5,5" || preset == "blur,10,10"
    }

    /// Decode complete horizontal bands only. A flagged strip clears its
    /// entire row to transparent gray before copying the narrower PNG. Keep
    /// straight BGRA through the color operations, including partial alpha.
    static func portraitPixels(_ data: Data, source: ScriptLocation, descriptor: String) throws
        -> (width: Int, height: Int, bgra: Data) {
        guard isPortraitBitmap(source), isPortraitPreset(descriptor),
              data.count == source.byteLength, data.sha256Hex == source.sourceSHA256 else {
            throw ResourceError.rejected("fifth_portrait_bitmap_identity")
        }
        let layout = try DPNGDescriptor.parse(data)
        let w = layout.width, h = layout.height
        guard layout.headerField == 1, layout.tiles.count == 8, (1...4096).contains(w),
              h == 720, w <= 4_194_304 / h else {
            throw ResourceError.rejected("fifth_portrait_bitmap_shape")
        }
        var row = 0
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for tile in layout.tiles {
            let clear = tile.flags == [1, 0]
            guard tile.y == row, tile.height > 0,
                  clear || (tile.flags == [0, 0] && tile.x == 0 && tile.width == w),
                  tile.payload.isEmpty == (tile.width == 0) else {
                throw ResourceError.rejected("fifth_portrait_bitmap_band")
            }
            row += tile.height
            if clear {
                for i in stride(from: tile.y * w * 4, to: row * w * 4, by: 4) {
                    pixels[i] = 136
                    pixels[i + 1] = 136
                    pixels[i + 2] = 136
                }
            }
            if tile.payload.isEmpty { continue }
            let rows = try ResourceImage.straightPNGPixels(data.subdata(in: tile.payload))
            guard rows.count == tile.height, rows.allSatisfy({ $0.count == tile.width }) else {
                throw ResourceError.rejected("fifth_portrait_bitmap_tile")
            }
            for (dy, values) in rows.enumerated() {
                var i = ((tile.y + dy) * w + tile.x) * 4
                for value in values {
                    pixels[i] = value.x
                    pixels[i + 1] = value.y
                    pixels[i + 2] = value.z
                    pixels[i + 3] = value.w
                    i += 4
                }
            }
        }
        guard row == h else { throw ResourceError.rejected("fifth_portrait_bitmap_gap") }
        if let blur = BlurFilterCandidate.parameters(descriptor) {
            let result = try BlurFilterCandidate.apply(Data(pixels), width: w, height: h,
                horizontal: blur.horizontal, vertical: blur.vertical)
            return (w, h, result)
        }
        let gray = try ChromaFilterCandidate.desaturate(Data(pixels), width: w, height: h)
        return (w, h, try ChromaFilterCandidate.screenFill(gray, width: w, height: h, color: 0xff44_2211))
    }

    // The M ending resolves this background from the later pack. The
    // same logical name in data3 is a different image. Keep the resolved
    // source through both binding and decoding, with no fallback lookup.
    private static func supportsJPEG(_ source: ScriptLocation) -> Bool {
        guard source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
              source.sourceFile.lowercased().hasSuffix(".jpg") else { return false }
        if source.sourceFile.hasPrefix("data3.pack/") { return true }
        return source.sourceFile == "data8.pack/画像/bg/bg_旅館玄関前昼.jpg" &&
            source.byteLength == 917997 &&
            source.sourceSHA256 == "229296184c779049abb5296a4831992cbf1ac753858a6e63b278d0e422eaab1d"
    }

    static func background(_ layer: Layer) throws -> String? {
        let source = layer.resource, binding = layer.boundTextureLocations
        let filters = layer.filterOverrides, member = layer.selectedMember
        guard !filters.isEmpty, binding.isEmpty, !layer.isTheoraResource,
              source.sourceFile.lowercased().hasSuffix(".jpg") || source.sourceFile.lowercased().hasSuffix(".png")
              else { return nil }
        if K18SepiaFilterProfile.matches(source:source,member:member,bindings:binding,filters:filters) {
            return K18SepiaFilterProfile.descriptor
        }
        if K07SepiaFilterProfile.matchesBackground(source:source,member:member,bindings:binding,filters:filters) {
            return K07SepiaFilterProfile.descriptor
        }
        if K07ChromaFilterProfile.matches(source:source,member:member,bindings:binding,filters:filters) {
            return K07ChromaFilterProfile.descriptor
        }
        if filters.count == 1, let descriptor = filters[0],
           (member == nil || member == 0), BlurFilterCandidate.parameters(descriptor) != nil {
            return descriptor
        }
        // The K02 script leaves slot zero in effect across an image
        // replacement. A verified JPEG uses a single bitmap, even when
        // all four descriptor fields contain the same terminated value.
        if member == 0, supportsJPEG(source),
           let first = filters[0], filters.count == 1 ||
              (filters.count == 4 && (0..<4).allSatisfy({ filters[Int32($0)] == first })) {
            // K07 imgfilterbase:blur20 writes four identical terminated
            // descriptors. The single JPEG uses one pass over slot zero.
            let filter = first.hasSuffix("\\") ? String(first.dropLast()) : first
            if BlurFilterCandidate.parameters(filter) != nil { return filter }
            if filter == K07SepiaFilterProfile.descriptor {
                return K07SepiaFilterProfile.descriptor
            }
            if first == K07ChromaFilterProfile.descriptor || first + "\\" == K07ChromaFilterProfile.descriptor {
                return K07ChromaFilterProfile.descriptor
            }
        }
        if FifthRoute.selected != nil {
            FifthRoute.record("unsupportedFilter",["source":source.sourceSHA256,"member":member ?? -1,
                "slots":filters.keys.sorted(),"descriptors":filters.values.map { Data($0.utf8).sha256Hex }])
        }
        throw ResourceError.rejected("fifth_background_filter_binding")
    }

    // The conversion below is limited to single, opaque, catalog-bound
    // JPEGs. Do not treat a tiled DPNG as an opaque input.
    private static func filteredJPEG(_ data: Data, source: ScriptLocation, sepia: Bool) throws -> CGImage {
        guard supportsJPEG(source), source.byteLength == data.count,
              data.sha256Hex == source.sourceSHA256,
              InventoryScanner.signature(data) == "JPEG" else { throw ResourceError.rejected("fifth_filtered_jpeg_source") }
        let original = try ResourceImage.decode(data).image
        let w = original.width, h = original.height
        let layout = CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let space = CGColorSpaceCreateDeviceRGB()
        guard (1...4096).contains(w), (1...4096).contains(h), w*h <= 4_194_304,
              let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                  space:space,bitmapInfo:layout.rawValue), let p = context.data else {
            throw ResourceError.rejected("fifth_filtered_jpeg_shape")
        }
        context.setBlendMode(.copy)
        context.draw(original,in:CGRect(x:0,y:0,width:w,height:h))
        let pixels = Data(bytes:p,count:w*h*4)
        guard stride(from:3,to:pixels.count,by:4).allSatisfy({ pixels[$0]==255 }) else {
            throw ResourceError.rejected("fifth_filtered_jpeg_alpha")
        }
        let gray = try ChromaFilterCandidate.desaturate(pixels,width:w,height:h)
        let result = sepia ? try ChromaFilterCandidate.screenFill(gray,width:w,height:h,color:0xff44_2211) : gray
        guard let provider = CGDataProvider(data:result as CFData),
              let image = CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,
                    space:space,bitmapInfo:layout,provider:provider,decode:nil,shouldInterpolate:false,
                    intent:.defaultIntent) else { throw ResourceError.rejected("fifth_filtered_jpeg_image") }
        return image
    }

    static func render(_ data: Data, source: ScriptLocation, descriptor: String) throws -> CGImage {
        let picture: CGImage
        let kind: String
        if descriptor == K07SepiaFilterProfile.descriptor, K07SepiaFilterProfile.matchesRaster(source) {
            let result = try ResourceImage.savedK07SepiaRaster(data,source:source,descriptor:descriptor)
            picture = try ResourceImage.decode(result.png).image
            kind = "sepia7"
        } else if descriptor == K18SepiaFilterProfile.descriptor, K18SepiaFilterProfile.height(for:source) != nil {
            picture = try ResourceImage.savedK18SepiaRaster(data,source:source,descriptor:descriptor).raster.image
            kind = "sepia18"
        } else if descriptor == K07ChromaFilterProfile.descriptor, K07ChromaFilterProfile.matchesSource(source) {
            picture = try ResourceImage.savedK07ChromaRaster(data,source:source,descriptor:descriptor).raster.image
            kind = "chroma7"
        } else if isPortraitBitmap(source), isPortraitPreset(descriptor) {
            let result = try portraitPixels(data, source: source, descriptor: descriptor)
            var rgba = [UInt8](result.bgra)
            for i in stride(from: 0, to: rgba.count, by: 4) { rgba.swapAt(i, i + 2) }
            let png = try ResourceImage.encodeStraightRGBA(rgba, width: result.width, height: result.height)
            picture = try ResourceImage.decode(png).image
            kind = descriptor == K07SepiaFilterProfile.descriptor ? "portraitSepia" : "portraitBlur"
        } else if descriptor == K07SepiaFilterProfile.descriptor || descriptor == K07ChromaFilterProfile.descriptor {
            let sepia = descriptor == K07SepiaFilterProfile.descriptor
            picture = try filteredJPEG(data,source:source,sepia:sepia)
            kind = sepia ? "jpegSepia" : "jpegChroma"
        } else if let stops = verticalStops(descriptor) {
            picture = try gradient(data,source:source,middle:stops.middle,end:stops.end)
            kind = "verticalGradient"
        } else if ImageGradientOverlayCandidate.supports(descriptor) {
            let result = try ResourceImage.savedK05GradientRaster(data,source:source,descriptor:descriptor)
            picture = try ResourceImage.decode(result.png).image
            kind = "gradient"
        } else {
            picture = try ResourceImage.savedBlurRaster(data,source:source,descriptor:descriptor).raster.image
            kind = "blur"
        }
        if FifthRoute.selected != nil {
            FifthRoute.record("rasterFilter",["kind":kind,"source":source.sourceSHA256,
                "descriptor":Data(descriptor.utf8).sha256Hex,"width":picture.width,"height":picture.height])
        }
        return picture
    }
}
