import CoreGraphics
if let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
   let window = windows.first(where: { ($0[kCGWindowOwnerName as String] as? String) == "Sweepward" && ($0[kCGWindowLayer as String] as? Int) == 0 }),
   let id = window[kCGWindowNumber as String] as? Int { print(id) }
