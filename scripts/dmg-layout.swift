// The disk image's Finder window: its background picture and the .DS_Store
// that sets the window's size, the icon positions and the background.
// scripts/make-dmg.sh runs this; nothing here scripts Finder.
//
//   dmg-layout background DIR   write DIR/background.tiff (1x and 2x)
//   dmg-layout write VOLUME     write VOLUME/.DS_Store
//   dmg-layout check VOLUME     read VOLUME/.DS_Store back, print every record,
//                               and fail unless it is exactly the layout below
//   dmg-layout selftest         write and read back stores of many sizes
//
// Run it with `xcrun swift scripts/dmg-layout.swift ...`, or compile it once
// with `xcrun swiftc -o dmg-layout scripts/dmg-layout.swift`.
//
// The .DS_Store is written on the mounted, writable image, not committed: its
// background reference (an alias record and a bookmark) names that volume and
// the background file's IDs on it, which only exist once the image is made.
// The format is Finder's private one, as documented by third parties: the
// buddy allocator and B-tree file layout (Mark Mentovai; Wim Lewis's
// Mac::Finder::DSStore) and the alias record version 2 (Alastair Houghton's
// mac_alias). Only the parts this layout uses are written or read here.

import CoreGraphics
import CoreFoundation
import Foundation
import ImageIO

// MARK: - The layout

enum Layout {
    static let volumeName = "PR Bar"
    /// Window content size in points; the background is drawn at this size.
    static let width = 600
    static let height = 400
    /// Where the window opens, from the top left of the screen.
    static let windowX = 200
    static let windowY = 120
    static let iconSize = 128.0
    static let textSize = 12.0
    /// Icon centres, in points from the top left of the window's content.
    static let icons: [(name: String, x: UInt32, y: UInt32)] = [
        ("Applications", 450, 180),
        ("PRBar.app", 150, 180),
    ]
    static let backgroundFolder = ".background"
    static let backgroundFile = "background.tiff"

    static var windowBounds: String {
        "{{\(windowX), \(windowY)}, {\(width), \(height)}}"
    }

    /// Finder's window settings ("bwsp"): no toolbar, sidebar, status bar,
    /// path bar or tab bar.
    static let windowSettings: [String: Any] = [
        "WindowBounds": windowBounds,
        "ShowToolbar": false,
        "ShowSidebar": false,
        "ContainerShowSidebar": false,
        "ShowStatusBar": false,
        "ShowPathbar": false,
        "ShowTabView": false,
        "PreviewPaneVisibility": false,
    ]

    /// Finder's icon view settings ("icvp") apart from the background alias.
    static let iconViewSettings: [String: Any] = [
        "viewOptionsVersion": NSNumber(value: 1),
        "arrangeBy": "none",
        "iconSize": NSNumber(value: iconSize),
        "textSize": NSNumber(value: textSize),
        "gridSpacing": NSNumber(value: 100.0),
        "gridOffsetX": NSNumber(value: 0.0),
        "gridOffsetY": NSNumber(value: 0.0),
        "labelOnBottom": true,
        "showItemInfo": false,
        "showIconPreview": false,
        // 2: the background is a picture, named by backgroundImageAlias.
        "backgroundType": NSNumber(value: 2),
        "backgroundColorRed": NSNumber(value: 1.0),
        "backgroundColorGreen": NSNumber(value: 1.0),
        "backgroundColorBlue": NSNumber(value: 1.0),
        "scrollPositionX": NSNumber(value: 0.0),
        "scrollPositionY": NSNumber(value: 0.0),
    ]
}

// MARK: - Errors and byte helpers

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func be16(_ v: UInt16) -> Data { Data([UInt8(v >> 8), UInt8(v & 0xff)]) }
func be32(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]) }
func be64(_ v: UInt64) -> Data { be32(UInt32(v >> 32)) + be32(UInt32(v & 0xffff_ffff)) }
func fourCC(_ s: String) -> Data {
    let d = Data(s.utf8)
    precondition(d.count == 4, "not a four-character code: \(s)")
    return d
}

struct Reader {
    let data: Data
    var pos: Int
    init(_ data: Data, at pos: Int = 0) { self.data = data; self.pos = pos }
    mutating func bytes(_ n: Int) throws -> Data {
        guard n >= 0, pos >= 0, pos + n <= data.count else { throw Failure("read past the end (offset \(pos), \(n) bytes)") }
        let d = data.subdata(in: (data.startIndex + pos)..<(data.startIndex + pos + n))
        pos += n
        return d
    }
    mutating func u8() throws -> UInt8 { try bytes(1)[0] }
    mutating func u16() throws -> UInt16 { try bytes(2).reduce(0) { $0 << 8 | UInt16($1) } }
    mutating func u32() throws -> UInt32 { try bytes(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func u64() throws -> UInt64 { try bytes(8).reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func fourCC() throws -> String { String(decoding: try bytes(4), as: UTF8.self) }
}

// MARK: - The background picture

func drawBackground(scale: Int) throws -> CGImage {
    let w = Layout.width * scale, h = Layout.height * scale
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure("could not make a bitmap context") }
    // Points, from the top left, like Finder's icon positions.
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    ctx.translateBy(x: 0, y: CGFloat(Layout.height))
    ctx.scaleBy(x: 1, y: -1)

    // A plain light ground.
    ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: Layout.width, height: Layout.height))

    // An arrow from the app (left) to Applications (right), level with the
    // icons' centres and clear of the 128-point icons.
    guard let app = Layout.icons.first(where: { $0.name == "PRBar.app" }),
          let apps = Layout.icons.first(where: { $0.name == "Applications" })
    else { throw Failure("the layout has no PRBar.app or Applications") }
    let y = CGFloat(app.y)
    let start = CGFloat(app.x) + Layout.iconSize / 2 + 22
    let tip = CGFloat(apps.x) - Layout.iconSize / 2 - 22
    let head: CGFloat = 26
    ctx.setFillColor(CGColor(srgbRed: 0.56, green: 0.56, blue: 0.59, alpha: 1))
    ctx.setStrokeColor(CGColor(srgbRed: 0.56, green: 0.56, blue: 0.59, alpha: 1))
    ctx.setLineWidth(8)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: start, y: y))
    ctx.addLine(to: CGPoint(x: tip - head + 2, y: y))
    ctx.strokePath()
    ctx.move(to: CGPoint(x: tip, y: y))
    ctx.addLine(to: CGPoint(x: tip - head, y: y - 17))
    ctx.addLine(to: CGPoint(x: tip - head, y: y + 17))
    ctx.closePath()
    ctx.fillPath()

    guard let image = ctx.makeImage() else { throw Failure("could not draw the background") }
    return image
}

/// One TIFF with the 1x picture (72 dpi) and the 2x picture (144 dpi), the
/// form Finder uses for a Retina background (as `tiffutil -cathidpicheck`
/// makes).
func writeBackground(dir: String) throws {
    let url = URL(fileURLWithPath: dir).appendingPathComponent(Layout.backgroundFile)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 2, nil) else {
        throw Failure("could not create \(url.path)")
    }
    for scale in [1, 2] {
        let dpi = 72 * scale
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5], // LZW
        ]
        CGImageDestinationAddImage(dest, try drawBackground(scale: scale), props as CFDictionary)
    }
    guard CGImageDestinationFinalize(dest) else { throw Failure("could not write \(url.path)") }
    print("Wrote \(url.path)")
}

func checkBackground(path: String) throws -> String {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          CGImageSourceGetType(src) as String? == "public.tiff"
    else { throw Failure("\(path) is not a TIFF") }
    let count = CGImageSourceGetCount(src)
    guard count == 2 else { throw Failure("\(path) holds \(count) images, not 2 (1x and 2x)") }
    var found: [String] = []
    for i in 0..<count {
        let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] ?? [:]
        let w = p[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = p[kCGImagePropertyPixelHeight] as? Int ?? 0
        let dpi = (p[kCGImagePropertyDPIWidth] as? Double).map { Int($0.rounded()) } ?? 0
        let scale = i + 1
        guard w == Layout.width * scale, h == Layout.height * scale, dpi == 72 * scale else {
            throw Failure("\(path) image \(i) is \(w)x\(h) at \(dpi) dpi, not \(Layout.width * scale)x\(Layout.height * scale) at \(72 * scale) dpi")
        }
        found.append("\(w)x\(h) at \(dpi) dpi")
    }
    return found.joined(separator: ", ")
}

// MARK: - Alias record (version 2) and bookmark for the background

/// Seconds from 1904-01-01 (the HFS epoch) to 1970-01-01.
let hfsEpochOffset: Double = 2_082_844_800

func pascal(_ s: String, size: Int) throws -> Data {
    let bytes = Data(s.replacingOccurrences(of: ":", with: "/").utf8)
    guard bytes.count < size else { throw Failure("'\(s)' is too long for an alias record") }
    return Data([UInt8(bytes.count)]) + bytes + Data(count: size - 1 - bytes.count)
}

func tagged(_ tag: Int16, _ payload: Data) -> Data {
    var d = be16(UInt16(bitPattern: tag)) + be16(UInt16(payload.count)) + payload
    if payload.count % 2 == 1 { d.append(0) }
    return d
}

func utf16Field(_ s: String) -> Data {
    let units = Array(s.replacingOccurrences(of: ":", with: "/").utf16)
    var d = be16(UInt16(units.count))
    for u in units { d += be16(u) }
    return d
}

func statOf(_ path: String) throws -> stat {
    var st = stat()
    guard lstat(path, &st) == 0 else { throw Failure("cannot stat \(path): \(String(cString: strerror(errno)))") }
    return st
}

/// An alias record for VOLUME/.background/background.tiff, as Finder writes
/// into icvp's backgroundImageAlias: the volume's name and creation date, and
/// the file's and its folder's catalog node IDs (inode numbers on HFS+).
func backgroundAlias(volume: String) throws -> Data {
    let folderPath = volume + "/" + Layout.backgroundFolder
    let filePath = folderPath + "/" + Layout.backgroundFile
    var fs = statfs()
    guard statfs(volume, &fs) == 0 else { throw Failure("cannot statfs \(volume)") }
    let fsType = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    guard fsType == "hfs" else { throw Failure("\(volume) is \(fsType), not HFS+") }

    let volumeURL = URL(fileURLWithPath: volume)
    let values = try volumeURL.resourceValues(forKeys: [.volumeNameKey, .creationDateKey])
    guard let volumeName = values.volumeName, let volumeCreated = values.creationDate else {
        throw Failure("cannot read the name and creation date of \(volume)")
    }
    guard volumeName == Layout.volumeName else { throw Failure("the volume is named '\(volumeName)', not '\(Layout.volumeName)'") }
    let file = try statOf(filePath)
    let folder = try statOf(folderPath)
    let fileCreated = Double(file.st_birthtimespec.tv_sec)
    let volDate = volumeCreated.timeIntervalSince1970.rounded(.down) + hfsEpochOffset
    let crDate = fileCreated + hfsEpochOffset

    var body = Data()
    body += be16(0) // kind: file
    body += try pascal(volumeName, size: 28)
    body += be32(UInt32(volDate))
    body += Data("H+".utf8) // file system: HFS+
    body += be16(0) // disk type: fixed
    body += be32(UInt32(folder.st_ino))
    body += try pascal(Layout.backgroundFile, size: 64)
    body += be32(UInt32(file.st_ino))
    body += be32(UInt32(crDate))
    body += Data(count: 4) // creator code
    body += Data(count: 4) // type code
    body += be16(UInt16(bitPattern: -1)) // levels from
    body += be16(UInt16(bitPattern: -1)) // levels to
    body += be32(0) // volume attributes
    body += be16(0) // volume file system ID
    body += Data(count: 10)
    // Tagged fields, in the order Finder writes them.
    body += tagged(0, Data(Layout.backgroundFolder.utf8)) // parent folder name
    body += tagged(16, be64(UInt64(volDate * 65536))) // volume creation date, high resolution
    body += tagged(17, be64(UInt64(crDate * 65536))) // file creation date, high resolution
    body += tagged(1, be32(UInt32(folder.st_ino))) // catalog node ID path
    body += tagged(2, Data("\(volumeName):\(Layout.backgroundFolder):\(Layout.backgroundFile)".utf8)) // Carbon path
    body += tagged(14, utf16Field(Layout.backgroundFile)) // file name, UTF-16
    body += tagged(15, utf16Field(volumeName)) // volume name, UTF-16
    body += tagged(18, Data("/\(Layout.backgroundFolder)/\(Layout.backgroundFile)".utf8)) // POSIX path on the volume
    body += tagged(19, Data(volume.utf8)) // POSIX path of the mount point when written
    body += be16(UInt16(bitPattern: -1)) + be16(0) // end

    // Header: application info, total length, version 2.
    return Data(count: 4) + be16(UInt16(8 + body.count)) + be16(2) + body
}

func backgroundBookmark(volume: String) throws -> Data {
    let url = URL(fileURLWithPath: volume).appendingPathComponent(Layout.backgroundFolder).appendingPathComponent(Layout.backgroundFile)
    return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
}

// MARK: - .DS_Store records

enum Value: Equatable {
    case long(UInt32)
    case shor(UInt32)
    case bool(Bool)
    case type(String)
    case blob(Data)
    case ustr(String)
    case comp(UInt64)
    case dutc(UInt64)
}

struct Record {
    let name: String
    let code: String
    let value: Value

    func encoded() -> Data {
        let units = Array(name.utf16)
        var d = be32(UInt32(units.count))
        for u in units { d += be16(u) }
        d += fourCC(code)
        switch value {
        case .long(let v): d += fourCC("long") + be32(v)
        case .shor(let v): d += fourCC("shor") + be32(v)
        case .bool(let v): d += fourCC("bool") + Data([v ? 1 : 0])
        case .type(let v): d += fourCC("type") + fourCC(v)
        case .blob(let v): d += fourCC("blob") + be32(UInt32(v.count)) + v
        case .ustr(let v):
            let u = Array(v.utf16)
            d += fourCC("ustr") + be32(UInt32(u.count))
            for c in u { d += be16(c) }
        case .comp(let v): d += fourCC("comp") + be64(v)
        case .dutc(let v): d += fourCC("dutc") + be64(v)
        }
        return d
    }

    static func decode(_ r: inout Reader) throws -> Record {
        let n = Int(try r.u32())
        var units: [UInt16] = []
        for _ in 0..<n { units.append(try r.u16()) }
        let name = String(decoding: units, as: UTF16.self)
        let code = try r.fourCC()
        let type = try r.fourCC()
        let value: Value
        switch type {
        case "long": value = .long(try r.u32())
        case "shor": value = .shor(try r.u32())
        case "bool": value = .bool(try r.u8() != 0)
        case "type": value = .type(try r.fourCC())
        case "blob": value = .blob(try r.bytes(Int(try r.u32())))
        case "ustr":
            let len = Int(try r.u32())
            var u: [UInt16] = []
            for _ in 0..<len { u.append(try r.u16()) }
            value = .ustr(String(decoding: u, as: UTF16.self))
        case "comp": value = .comp(try r.u64())
        case "dutc": value = .dutc(try r.u64())
        default: throw Failure("record \(name) \(code) has unknown type \(type)")
        }
        return Record(name: name, code: code, value: value)
    }
}

func iconLocation(x: UInt32, y: UInt32) -> Data {
    be32(x) + be32(y) + be32(0xffff_ffff) + be32(0xffff_0000)
}

func binaryPlist(_ object: Any) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
}

func recordOrder(_ x: Record, _ y: Record) -> Bool {
    let a = x.name.lowercased(), b = y.name.lowercased()
    return a != b ? a < b : x.code < y.code
}

func layoutRecords(alias: Data, bookmark: Data) throws -> [Record] {
    var iconView = Layout.iconViewSettings
    iconView["backgroundImageAlias"] = alias
    var records = [
        Record(name: ".", code: "bwsp", value: .blob(try binaryPlist(Layout.windowSettings))),
        Record(name: ".", code: "icvp", value: .blob(try binaryPlist(iconView))),
        Record(name: ".", code: "pBBk", value: .blob(bookmark)),
        Record(name: ".", code: "vSrn", value: .long(1)),
        Record(name: ".", code: "vstl", value: .type("icnv")), // icon view
    ]
    for icon in Layout.icons {
        records.append(Record(name: icon.name, code: "Iloc", value: .blob(iconLocation(x: icon.x, y: icon.y))))
    }
    // Finder keeps records sorted by file name, ignoring case, then by code.
    return records.sorted(by: recordOrder)
}

// MARK: - .DS_Store file: buddy allocator and B-tree

/// Block addresses are an offset (from byte 4 of the file) and log2 of the
/// block's size in the low five bits.
func address(offset: UInt32, width: UInt32) -> UInt32 { offset | width }

/// Finder's B-tree page size: every node is one 4096-byte block.
let pageSize = 4096

/// A B-tree node before it is given a block: a leaf holds records; an
/// internal node holds (left child, record) pairs and a rightmost child.
indirect enum Node {
    case leaf([Record])
    case `internal`([(Node, Record)], Node)

    var encodedSize: Int {
        switch self {
        case .leaf(let rs): return rs.reduce(8) { $0 + $1.encoded().count }
        case .internal(let pairs, _): return pairs.reduce(8) { $0 + 4 + $1.1.encoded().count }
        }
    }
}

/// Builds a balanced B-tree over the sorted records. When every record fits
/// in one page, that is a single leaf, which is what Finder writes for a
/// small folder. Otherwise the records are packed into leaves in order, the
/// record between two leaves goes up a level as their separator, and the
/// separators are packed the same way, until one node holds the rest. Every
/// leaf is at the same depth and no node is empty. It fails, with a message,
/// only for shapes this layout can't have: two neighbouring records too large
/// to share a page with nothing between them, or more than about 250 nodes
/// (the allocator's root block is one 2048-byte block).
func buildTree(_ records: [Record]) throws -> (root: Node, levels: Int) {
    for r in records where 8 + 4 + r.encoded().count > pageSize {
        throw Failure("record \(r.name) \(r.code) is \(r.encoded().count) bytes, too large for a \(pageSize)-byte node")
    }
    // Pack items into groups: each group fills a node; the item after a full
    // group separates it from the next. Item sizes include what the node
    // stores per item (4 bytes for a child pointer in an internal node).
    func pack<T>(_ items: [T], size: (T) -> Int) throws -> (groups: [[T]], separators: [T]) {
        var groups: [[T]] = [[]], seps: [T] = []
        var used = 8, i = 0
        while i < items.count {
            let s = size(items[i])
            if used + s <= pageSize || groups[groups.count - 1].isEmpty {
                groups[groups.count - 1].append(items[i]); used += s; i += 1
            } else if i + 1 < items.count {
                seps.append(items[i]); groups.append([]); used = 8; i += 1
            } else {
                // The last item doesn't fit: it starts a new group, and the
                // previous group's last item becomes the separator.
                guard groups[groups.count - 1].count > 1 else {
                    throw Failure("cannot build a B-tree: two neighbouring records don't fit one page together and nothing can go between them")
                }
                seps.append(groups[groups.count - 1].removeLast())
                groups.append([items[i]]); i += 1
            }
        }
        return (groups, seps)
    }

    let level = try pack(records) { $0.encoded().count }
    var nodes: [Node] = level.groups.map { .leaf($0) }
    var seps = level.separators
    var levels = 0
    while nodes.count > 1 {
        // Pair each separator with the node to its left; the last node is the
        // rightmost child. Then pack those pairs into internal nodes.
        let pairs = Array(zip(nodes.dropLast(), seps))
        var last = nodes[nodes.count - 1]
        let packed = try pack(pairs) { 4 + $0.1.encoded().count }
        var upper: [Node] = []
        // Each group of pairs is one internal node; its rightmost child is
        // the left child of the separator that follows it (or, for the last
        // group, the level's last node).
        for (gi, group) in packed.groups.enumerated() {
            let right: Node = gi < packed.separators.count ? packed.separators[gi].0 : last
            upper.append(.internal(group, right))
        }
        last = upper[upper.count - 1]
        nodes = upper
        seps = packed.separators.map { $0.1 }
        levels += 1
    }
    return (nodes[0], levels)
}

func dsStore(records: [Record]) throws -> Data {
    let tree = try buildTree(records)

    // Give each node a block, in order: block 0 is the allocator's root
    // block (2048 bytes at 2048), block 1 the "DSDB" header (32 bytes at 32),
    // then one 4096-byte block per node, at 4096, 8192, ... The file header
    // occupies 32 bytes at 0. With one node this is the layout of a new
    // store as Mac::Finder::DSStore and mac_alias's ds_store describe it.
    let rootOffset: UInt32 = 2048, rootWidth: UInt32 = 11
    let dsdbOffset: UInt32 = 32, dsdbWidth: UInt32 = 5
    var nodeBlocks: [Data] = []
    func place(_ node: Node) -> UInt32 {
        let id = UInt32(2 + nodeBlocks.count)
        nodeBlocks.append(Data())
        var d: Data
        switch node {
        case .leaf(let rs):
            d = be32(0) + be32(UInt32(rs.count))
            for r in rs { d += r.encoded() }
        case .internal(let pairs, let right):
            var body = Data()
            for (child, r) in pairs { body += be32(place(child)) + r.encoded() }
            d = be32(place(right)) + be32(UInt32(pairs.count)) + body
        }
        precondition(d.count <= pageSize)
        nodeBlocks[Int(id) - 2] = d
        return id
    }
    let rootNode = place(tree.root)

    let dsdb = be32(rootNode) + be32(UInt32(tree.levels)) + be32(UInt32(records.count))
        + be32(UInt32(nodeBlocks.count)) + be32(UInt32(pageSize))

    var allocated: [(offset: UInt32, width: UInt32)] = [(0, 5), (dsdbOffset, dsdbWidth), (rootOffset, rootWidth)]
    var addresses = [address(offset: rootOffset, width: rootWidth), address(offset: dsdbOffset, width: dsdbWidth)]
    for i in nodeBlocks.indices {
        let offset = UInt32(4096 * (i + 1))
        allocated.append((offset, 12))
        addresses.append(address(offset: offset, width: 12))
    }
    // Free lists, one per width 0...31: the buddy blocks of the 2 GiB space
    // that hold none of the blocks above.
    var free = [[UInt32]](repeating: [], count: 32)
    func split(_ offset: UInt32, _ width: UInt32) {
        let end = UInt64(offset) + (1 << UInt64(width))
        if allocated.contains(where: { $0.offset == offset && $0.width == width }) { return }
        if !allocated.contains(where: { UInt64($0.offset) < end && UInt64($0.offset) + (1 << UInt64($0.width)) > UInt64(offset) }) {
            free[Int(width)].append(offset); return
        }
        split(offset, width - 1)
        split(offset + (1 << (width - 1)), width - 1)
    }
    split(0, 31)

    var root = be32(UInt32(addresses.count)) + be32(0)
    for a in addresses { root += be32(a) }
    root += Data(count: ((256 - addresses.count % 256) % 256) * 4) // the address table is kept in pages of 256
    root += be32(1) + Data([4]) + fourCC("DSDB") + be32(1) // table of contents: DSDB is block 1
    for list in free {
        root += be32(UInt32(list.count))
        for o in list { root += be32(o) }
    }
    guard root.count <= 1 << rootWidth else { throw Failure("the allocator's root block would need \(root.count) bytes, more than \(1 << rootWidth)") }

    var space = Data(count: 4096 * (nodeBlocks.count + 1))
    func put(_ d: Data, at offset: UInt32) { space.replaceSubrange(Int(offset)..<(Int(offset) + d.count), with: d) }
    // Header: root block offset, its size (the whole block, as Finder writes
    // it) and the offset again, then 16 bytes that Finder writes and nothing
    // reads; these are the values Finder-written files hold.
    let header = fourCC("Bud1") + be32(rootOffset) + be32(1 << rootWidth) + be32(rootOffset)
        + Data([0x00, 0x00, 0x10, 0x0c, 0x00, 0x00, 0x00, 0x87, 0x00, 0x00, 0x20, 0x0b, 0x00, 0x00, 0x00, 0x00])
    put(header, at: 0)
    put(dsdb, at: dsdbOffset)
    put(root, at: rootOffset)
    for (i, d) in nodeBlocks.enumerated() { put(d, at: UInt32(4096 * (i + 1))) }
    return be32(1) + space
}

/// What a .DS_Store holds: its records in order, and each B-tree node's use.
struct Store {
    var records: [Record] = []
    var levels = 0
    var nodes: [(id: UInt32, leaf: Bool, used: Int)] = []

    var summary: String {
        let parts = nodes.map { "block \($0.id) \($0.leaf ? "leaf" : "internal") \($0.used) of \(pageSize) bytes (\(pageSize - $0.used) free)" }
        return "B-tree: \(nodes.count) node\(nodes.count == 1 ? "" : "s"), \(levels) internal level\(levels == 1 ? "" : "s"): " + parts.joined(separator: "; ")
    }
}

/// Reads any .DS_Store (not only ones written above): follows the allocator's
/// table of contents to the DSDB B-tree and returns every record in order.
func readDSStore(_ file: Data) throws -> Store {
    var r = Reader(file)
    guard try r.u32() == 1, try r.fourCC() == "Bud1" else { throw Failure("not a .DS_Store (no Bud1 header)") }
    let rootOffset = try r.u32()
    _ = try r.u32() // root block size
    guard try r.u32() == rootOffset else { throw Failure("the header's two root offsets differ") }
    func block(_ addr: UInt32) -> (offset: Int, size: Int) {
        (Int(addr & ~UInt32(0x1f)) + 4, 1 << Int(addr & 0x1f))
    }
    var root = Reader(file, at: Int(rootOffset) + 4)
    let count = Int(try root.u32())
    _ = try root.u32()
    var addresses: [UInt32] = []
    for _ in 0..<count { addresses.append(try root.u32()) }
    root.pos += ((256 - count % 256) % 256) * 4
    var toc: [String: UInt32] = [:]
    for _ in 0..<Int(try root.u32()) {
        let len = Int(try root.u8())
        let name = String(decoding: try root.bytes(len), as: UTF8.self)
        toc[name] = try root.u32()
    }
    // The allocated blocks, the free lists and the 32-byte file header must
    // tile the allocator's 2 GiB space exactly, with each block aligned.
    var spans: [(Int, Int)] = [(0, 32)]
    for a in addresses { let b = block(a); spans.append((b.offset - 4, b.size)) }
    for width in 0..<32 {
        for _ in 0..<Int(try root.u32()) { spans.append((Int(try root.u32()), 1 << width)) }
    }
    spans.sort { $0.0 < $1.0 }
    var next = 0
    for (offset, size) in spans {
        guard offset == next, offset % size == 0 else { throw Failure("the allocator's blocks don't tile its space (at offset \(offset))") }
        next = offset + size
    }
    guard next == 1 << 31 else { throw Failure("the allocator's blocks end at \(next), not 2 GiB") }

    guard let dsdbID = toc["DSDB"], Int(dsdbID) < addresses.count else { throw Failure("no DSDB entry") }
    var dsdb = Reader(file, at: block(addresses[Int(dsdbID)]).offset)
    let rootNode = try dsdb.u32()
    var store = Store()
    store.levels = Int(try dsdb.u32())
    let recordCount = try dsdb.u32()
    let nodeCount = try dsdb.u32()
    _ = try dsdb.u32() // page size

    var leafDepths = Set<Int>()
    func walk(_ id: UInt32, depth: Int) throws {
        guard depth < 16, Int(id) < addresses.count else { throw Failure("bad B-tree node \(id)") }
        let start = block(addresses[Int(id)]).offset
        var n = Reader(file, at: start)
        let p = try n.u32()
        let c = try n.u32()
        let index = store.nodes.count
        store.nodes.append((id, p == 0, 0))
        if p == 0 { leafDepths.insert(depth) }
        for _ in 0..<c {
            if p != 0 {
                let child = try n.u32()
                let saved = n.pos
                try walk(child, depth: depth + 1)
                n.pos = saved
            }
            store.records.append(try Record.decode(&n))
        }
        store.nodes[index].used = n.pos - start
        if p != 0 { try walk(p, depth: depth + 1) }
    }
    try walk(rootNode, depth: 0)
    guard store.records.count == Int(recordCount) else { throw Failure("DSDB says \(recordCount) records, found \(store.records.count)") }
    guard store.nodes.count == Int(nodeCount) else { throw Failure("DSDB says \(nodeCount) nodes, found \(store.nodes.count)") }
    guard leafDepths == [store.levels] else { throw Failure("leaves at depths \(leafDepths.sorted()), but DSDB says \(store.levels) internal levels") }
    guard store.nodes.allSatisfy({ $0.used <= pageSize }) else { throw Failure("a node is larger than a page") }
    return store
}

// MARK: - Commands

func plistDict(_ data: Data) throws -> [String: Any] {
    guard let d = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
        throw Failure("not a property list dictionary")
    }
    return d
}

func describe(_ any: Any) -> String {
    switch any {
    case let d as Data: return "<\(d.count) bytes>"
    case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): return n.boolValue ? "true" : "false"
    case let s as String: return "\"\(s)\""
    default: return "\(any)"
    }
}

func plistEqual(_ a: Any, _ b: Any) -> Bool {
    (a as AnyObject).isEqual(b as AnyObject)
}

/// Resolves an alias record or bookmark with Apple's own resolver, without
/// mounting or UI, to the file's real path.
func resolve(bookmark: Data) -> String? {
    var stale = false
    guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                             relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
    return url.resolvingSymlinksInPath().path
}

func resolve(alias: Data) -> String? {
    guard let bm = CFURLCreateBookmarkDataFromAliasRecord(kCFAllocatorDefault, alias as CFData)?.takeRetainedValue() else {
        return nil
    }
    return resolve(bookmark: bm as Data)
}

func check(volume: String) throws {
    let path = volume + "/.DS_Store"
    guard let file = FileManager.default.contents(atPath: path) else { throw Failure("cannot read \(path)") }
    let store = try readDSStore(file)
    let records = store.records
    let backgroundPath = URL(fileURLWithPath: volume).appendingPathComponent(Layout.backgroundFolder)
        .appendingPathComponent(Layout.backgroundFile).resolvingSymlinksInPath().path
    var problems: [String] = []
    print("\(path): \(file.count) bytes, \(records.count) records")
    print(store.summary)
    // The sorted order, as written, also makes a valid B-tree's in-order walk.
    if store.records.map({ "\($0.name) \($0.code)" }) != store.records.sorted(by: recordOrder).map({ "\($0.name) \($0.code)" }) {
        problems.append("the records are not in Finder's order")
    }
    for rec in records {
        var line = "  \(rec.name.debugDescription) \(rec.code) "
        switch (rec.code, rec.value) {
        case ("Iloc", .blob(let b)) where b.count == 16:
            var rr = Reader(b)
            let x = try rr.u32(), y = try rr.u32()
            line += "blob: icon centre (\(x), \(y))"
        case ("bwsp", .blob(let b)), ("icvp", .blob(let b)):
            let d = try plistDict(b)
            line += "blob: plist {" + d.keys.sorted().map { "\($0)=\(describe(d[$0]!))" }.joined(separator: ", ") + "}"
            if let alias = d["backgroundImageAlias"] as? Data {
                line += "\n      backgroundImageAlias resolves to: \(resolve(alias: alias) ?? "nothing")"
            }
        case ("pBBk", .blob(let b)):
            line += "blob: bookmark, \(b.count) bytes, resolves to: \(resolve(bookmark: b) ?? "nothing")"
        case (_, .long(let v)): line += "long: \(v)"
        case (_, .type(let v)): line += "type: \(v)"
        case (_, .bool(let v)): line += "bool: \(v)"
        case (_, .blob(let b)): line += "blob: \(b.count) bytes"
        default: line += "\(rec.value)"
        }
        print(line)
    }

    // Exactly the expected records, in Finder's order.
    let expected = try layoutRecords(alias: Data(), bookmark: Data())
    let keys = records.map { "\($0.name) \($0.code)" }
    let expectedKeys = expected.map { "\($0.name) \($0.code)" }
    if keys != expectedKeys { problems.append("records are \(keys), expected \(expectedKeys)") }

    func blob(_ name: String, _ code: String) -> Data? {
        if case .blob(let b)? = records.first(where: { $0.name == name && $0.code == code })?.value { return b }
        return nil
    }
    func value(_ name: String, _ code: String) -> Value? { records.first(where: { $0.name == name && $0.code == code })?.value }

    if let b = blob(".", "bwsp"), let d = try? plistDict(b) {
        for (k, v) in Layout.windowSettings where !(d[k].map { plistEqual($0, v) } ?? false) {
            problems.append("bwsp \(k) is \(d[k].map(describe) ?? "missing"), expected \(describe(v))")
        }
        if Set(d.keys) != Set(Layout.windowSettings.keys) { problems.append("bwsp keys are \(d.keys.sorted())") }
    } else { problems.append("no readable bwsp") }

    if let b = blob(".", "icvp"), let d = try? plistDict(b) {
        for (k, v) in Layout.iconViewSettings where !(d[k].map { plistEqual($0, v) } ?? false) {
            problems.append("icvp \(k) is \(d[k].map(describe) ?? "missing"), expected \(describe(v))")
        }
        if Set(d.keys) != Set(Layout.iconViewSettings.keys).union(["backgroundImageAlias"]) {
            problems.append("icvp keys are \(d.keys.sorted())")
        }
        let resolved = (d["backgroundImageAlias"] as? Data).flatMap { resolve(alias: $0) }
        if resolved != backgroundPath { problems.append("backgroundImageAlias resolves to \(resolved ?? "nothing"), not \(backgroundPath)") }
    } else { problems.append("no readable icvp") }

    let bookmarkResolved = blob(".", "pBBk").flatMap { resolve(bookmark: $0) }
    if bookmarkResolved != backgroundPath { problems.append("pBBk resolves to \(bookmarkResolved ?? "nothing"), not \(backgroundPath)") }
    if value(".", "vSrn") != .long(1) { problems.append("vSrn is not long 1") }
    if value(".", "vstl") != .type("icnv") { problems.append("vstl is not type icnv (icon view)") }
    for icon in Layout.icons where blob(icon.name, "Iloc") != iconLocation(x: icon.x, y: icon.y) {
        problems.append("\(icon.name) is not at (\(icon.x), \(icon.y))")
    }

    do {
        print("\(Layout.backgroundFolder)/\(Layout.backgroundFile): \(try checkBackground(path: backgroundPath))")
    } catch { problems.append("\(error)") }

    if !problems.isEmpty { throw Failure("the layout is not as intended:\n  " + problems.joined(separator: "\n  ")) }
    print("The window layout is as intended.")
}

/// Writes stores of many shapes in memory and reads each back: one leaf, and
/// trees that must split into several nodes and levels. Fails unless every
/// store reads back with the same records in order, balanced, with every node
/// within a page and the allocator's blocks tiling its space.
func selftest() throws {
    func record(_ i: Int, _ size: Int) -> Record {
        Record(name: String(format: "item %03d", i), code: "Iloc", value: .blob(Data(repeating: UInt8(i % 251), count: size)))
    }
    var cases: [(String, [Record])] = [
        ("the layout's shape, one leaf", try layoutRecords(alias: Data(count: 444), bookmark: Data(count: 2716))),
        ("the layout's shape, bookmark grown to 3600 bytes", try layoutRecords(alias: Data(count: 444), bookmark: Data(count: 3600))),
        ("the layout's shape, alias at 3000 bytes and bookmark at 3800", try layoutRecords(alias: Data(count: 3000), bookmark: Data(count: 3800))),
    ]
    var seed: UInt64 = 0x5eed
    func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
    for n in [1, 3, 4, 5, 10, 50, 400] {
        cases.append(("\(n) records of random sizes", (0..<n).map { record($0, 1 + random(1990)) }))
    }
    cases.append(("1000 small records", (0..<1000).map { record($0, 16) }))
    cases.append(("2 small records", [record(0, 100), record(1, 100)]))
    cases.append(("3 records of 4000 bytes", (0..<3).map { record($0, 4000) }))
    for (name, records) in cases {
        let sorted = records.sorted(by: recordOrder)
        let store = try readDSStore(try dsStore(records: sorted))
        guard store.records.map({ $0.encoded() }) == sorted.map({ $0.encoded() }) else { throw Failure("selftest \(name): records differ") }
        print("selftest \(name): \(store.nodes.count) node\(store.nodes.count == 1 ? "" : "s"), \(store.levels) internal level\(store.levels == 1 ? "" : "s"), read back")
    }
}

func write(volume: String) throws {
    let records = try layoutRecords(alias: try backgroundAlias(volume: volume), bookmark: try backgroundBookmark(volume: volume))
    let url = URL(fileURLWithPath: volume).appendingPathComponent(".DS_Store")
    try dsStore(records: records).write(to: url)
    print("Wrote \(url.path) with \(records.count) records")
}

let args = CommandLine.arguments
do {
    switch (args.count, args.count > 1 ? args[1] : "") {
    case (3, "background"): try writeBackground(dir: args[2])
    case (3, "write"): try write(volume: args[2])
    case (3, "check"): try check(volume: args[2])
    case (2, "selftest"): try selftest()
    default:
        FileHandle.standardError.write(Data("usage: dmg-layout background DIR | write VOLUME | check VOLUME | selftest\n".utf8))
        exit(2)
    }
} catch {
    FileHandle.standardError.write(Data("dmg-layout: \(error)\n".utf8))
    exit(1)
}
