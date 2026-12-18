import AppKit
import WebKit

/// Small, explicit tracker list, not a claim to block all tracking. Does not loosen network policy.
enum WebAdvancedPolicy {
    static let trackerDomains = ["google-analytics.com", "googletagmanager.com", "doubleclick.net", "hotjar.com", "hotjar.io"]
    static var trackerRulesJSON: String {
        let rules = trackerDomains.map { domain in
            ["trigger": ["url-filter": "^https?://([^/]+\\.)?" + domain.replacingOccurrences(of: ".", with: "\\.") + "[/:]"],
             "action": ["type": "block"]]
        }
        return String(data: try! JSONSerialization.data(withJSONObject: rules), encoding: .utf8)!
    }
    @MainActor private static let trackerRules = Task<WKContentRuleList, Error> {
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "Kinetic.Web.Trackers.v1", encodedContentRuleList: trackerRulesJSON) else {
            throw WebRendererError.networkPolicyUnavailable
        }
        return list
    }
    @MainActor static func install(on configuration: WKWebViewConfiguration, options: WebPlaybackOptions) async throws {
        configuration.defaultWebpagePreferences.allowsContentJavaScript = options.javaScriptEnabled
        if options.trackerBlockingEnabled { configuration.userContentController.add(try await trackerRules.value) }
    }
    static func cssScript(_ css: String) -> String {
        // JSON encoding prevents CSS text from escaping into executable JavaScript.
        let encoded = String(data: try! JSONSerialization.data(withJSONObject: [css]), encoding: .utf8)!
        return """
        (() => {
          const css = \(encoded)[0];
          let style = document.getElementById('__kinetic_custom_css_v1');
          if (!css) { style?.remove(); return; }
          if (!style) { style = document.createElement('style'); style.id = '__kinetic_custom_css_v1'; (document.head || document.documentElement).appendChild(style); }
          style.textContent = css;
        })();
        """
    }

    /// Inverse of the presentation transform; AppKit bottom-left -> CSS top-left.
    static func mousePoint(_ point: CGPoint, size: CGSize, options: WebPlaybackOptions, pageZoom: CGFloat) -> CGPoint? {
        guard pageZoom > 0, let local = viewPoint(point, size: size, options: options),
              local.x >= 0, local.x < size.width, local.y >= 0, local.y < size.height else { return nil }
        return CGPoint(x: local.x / pageZoom, y: (size.height - local.y) / pageZoom)
    }
    /// Inverse of the presentation transform in the web view's own (untransformed) AppKit coordinates; may lie outside it.
    static func viewPoint(_ point: CGPoint, size: CGSize, options: WebPlaybackOptions) -> CGPoint? {
        guard size.width > 0, size.height > 0, options.scale > 0 else { return nil }
        let x = point.x - size.width / 2 - options.panX * size.width
        let y = point.y - size.height / 2 + options.panY * size.height
        let angle = -options.rotationDegrees * .pi / 180
        return CGPoint(x: (x * cos(angle) - y * sin(angle)) / options.scale + size.width / 2,
                       y: (x * sin(angle) + y * cos(angle)) / options.scale + size.height / 2)
    }
    /// The presentation transform itself (the inverse of `viewPoint`): where a point of the untransformed web view shows.
    static func presentedPoint(_ point: CGPoint, size: CGSize, options: WebPlaybackOptions) -> CGPoint {
        let x = (point.x - size.width / 2) * options.scale, y = (point.y - size.height / 2) * options.scale
        let angle = options.rotationDegrees * .pi / 180
        return CGPoint(x: x * cos(angle) - y * sin(angle) + size.width / 2 + options.panX * size.width,
                       y: x * sin(angle) + y * cos(angle) + size.height / 2 - options.panY * size.height)
    }
    static func mouseScript(_ point: CGPoint) -> String {
        """
        (() => {
          const init = {clientX:\(point.x),clientY:\(point.y),bubbles:true,pointerId:1,pointerType:'mouse',isPrimary:true};
          const target = document.elementFromPoint(init.clientX, init.clientY) || document;
          target.dispatchEvent(new PointerEvent('pointermove', init));
          target.dispatchEvent(new MouseEvent('mousemove', init));
        })();
        """
    }
}

/// Wallpaper Engine web wallpapers read their settings through `window.wallpaperPropertyListener`.
/// Kinetic has no settings UI for them yet, so each page gets the defaults from its project.json once.
enum WebWallpaperProperties {
    static let maximumProjectBytes = 1 << 20

    /// `general.properties` of the wallpaper's project.json as `key: { type, value }`, values kept as
    /// bool / number / string. Empty when the file is missing, outside the folder, too large or unreadable.
    static func defaults(forWallpaperAt root: URL) -> [String: [String: Any]] {
        let file = root.appendingPathComponent("project.json")
        guard WebWallpaperPolicy.isInside(file, root: root) else { return [:] }
        let resolved = file.standardizedFileURL.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= maximumProjectBytes,
              var data = try? Data(contentsOf: resolved), data.count <= maximumProjectBytes else { return [:] }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
        guard let project = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let general = project["general"] as? [String: Any],
              let properties = general["properties"] as? [String: Any] else { return [:] }
        var result: [String: [String: Any]] = [:]
        for (key, raw) in properties {
            guard let property = raw as? [String: Any] else { continue }
            let value: Any
            switch property["value"] {
            // JSONSerialization keeps true / false as boolean NSNumbers, so they stay booleans when re-encoded.
            case let number as NSNumber: value = number
            case let string as String: value = string
            default: continue
            }
            var entry: [String: Any] = ["value": value]
            if let type = property["type"] as? String { entry["type"] = type }
            result[key] = entry
        }
        return result
    }

    /// A main-frame document-start script, or nil when there is nothing to deliver. After the load event it
    /// calls `applyUserProperties` once on the listener that is set; a listener assigned later gets it then.
    static func script(forWallpaperAt root: URL) -> String? {
        let properties = defaults(forWallpaperAt: root)
        guard !properties.isEmpty, JSONSerialization.isValidJSONObject([properties]),
              let data = try? JSONSerialization.data(withJSONObject: [properties], options: [.sortedKeys]),
              let encoded = String(data: data, encoding: .utf8) else { return nil }
        // JSON encoding keeps project.json text from escaping into executable JavaScript.
        return """
        (() => {
          'use strict';
          const properties = \(encoded)[0];
          let listener, loaded = false, delivered = false;
          const deliver = () => {
            if (delivered || !loaded) return;
            const target = window.wallpaperPropertyListener;
            if (!target || typeof target.applyUserProperties !== 'function') return;
            delivered = true;
            try { target.applyUserProperties(properties); } catch (error) { console.error(error); }
          };
          try {
            Object.defineProperty(window, 'wallpaperPropertyListener', {
              configurable: true, enumerable: true,
              get() { return listener; },
              set(value) { listener = value; deliver(); }
            });
          } catch (_) {}
          window.addEventListener('load', () => { loaded = true; deliver(); }, { once: true });
        })();
        """
    }
}
