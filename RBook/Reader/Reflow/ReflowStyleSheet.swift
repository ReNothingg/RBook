import Foundation

nonisolated enum ReflowStyleSheet {
    static func theme(_ s: ReflowSettings, pencil: PencilSettings) -> String {
        let scheme = s.colorScheme
        let fg = scheme.textHex
        let link = scheme.linkHex
        let dark = scheme.isDark
        let size = number(min(max(s.fontSize, 8), 96))
        let lineHeight = number(min(max(s.lineHeight, 0.9), 3.5))
        var css = ""

        css += ":root{color-scheme:\(dark ? "dark" : "light");-webkit-text-size-adjust:none!important;text-size-adjust:none!important;-webkit-tap-highlight-color:rgba(0,0,0,0);-webkit-touch-callout:none;}"
        css += "html{font-size:\(size)px!important;background:transparent!important;background-color:transparent!important;}"
        css += "body{background:transparent!important;background-color:transparent!important;background-image:none!important;color:\(fg)!important;line-height:\(lineHeight)!important;-webkit-user-select:text!important;user-select:text!important;overflow-wrap:break-word;word-wrap:break-word;-webkit-font-smoothing:antialiased;text-rendering:optimizeLegibility;font-kerning:normal;-webkit-font-kerning:normal;widows:2;orphans:2;}"
        css += "body *:not(sup):not(sub):not(rt):not(ruby):not(svg):not(svg *):not(math):not(math *){line-height:inherit!important;}"
        css += "body sup,body sub{line-height:0!important;}"

        let neutralize = !s.usePublisherStyles
        if let family = s.font.cssFamily {
            css += "body,body *:not(pre):not(code):not(kbd):not(samp):not(tt):not(var):not(svg):not(svg *):not(math):not(math *){font-family:\(family)!important;}"
        } else if neutralize {
            css += "body{font-family:ui-serif,'New York',Georgia,serif!important;}"
            css += "body *:not(pre):not(code):not(kbd):not(samp):not(tt):not(var):not(svg):not(svg *):not(math):not(math *){font-family:inherit!important;}"
        }
        css += "body pre,body code,body kbd,body samp,body tt{font-family:ui-monospace,Menlo,monospace!important;}"

        css += "body{font-size:1rem!important;}"
        if neutralize {
            css += "body *:not(h1):not(h2):not(h3):not(h4):not(h5):not(h6):not(sup):not(sub):not(small):not(big):not(svg):not(svg *):not(math):not(math *){font-size:inherit!important;}"
            css += "body h1{font-size:1.6em!important;}body h2{font-size:1.4em!important;}body h3{font-size:1.25em!important;}body h4{font-size:1.12em!important;}body h5,body h6{font-size:1em!important;}body small,body sub,body sup{font-size:0.75em!important;}body big{font-size:1.2em!important;}"
            css += "body *:not(svg):not(svg *){color:inherit!important;background-color:transparent!important;background-image:none!important;text-shadow:none!important;border-color:currentColor;}"
        } else if dark {
            css += "body *:not(svg):not(svg *){color:inherit!important;background-color:transparent!important;background-image:none!important;text-shadow:none!important;}"
        }
        css += "body a[href],body a[href] *{color:\(link)!important;}"
        css += "body a[href]{text-decoration-color:\(link)66;-webkit-text-decoration-color:\(link)66;}"

        switch s.textAlignment {
        case .justify:
            css += alignment("justify")
        case .left:
            css += alignment("start")
        case .publisher:
            break
        }

        if s.hyphenation {
            css += "body,body :is(p,li,dd,dt,blockquote,div,span,td,th,section,article,figcaption){-webkit-hyphens:auto!important;hyphens:auto!important;-webkit-hyphenate-limit-before:2;-webkit-hyphenate-limit-after:2;-webkit-hyphenate-limit-lines:2;}"
        } else {
            css += "body,body *{-webkit-hyphens:manual!important;hyphens:manual!important;}"
        }

        let indent = number(min(max(s.paragraphIndent, 0), 6))
        let spacing = number(min(max(s.paragraphSpacing, 0), 4))
        css += "body p:not([data-rb-keep]){text-indent:\(indent)em!important;}"
        css += "body p{margin-top:0!important;margin-bottom:\(spacing)em!important;}"

        if s.boldText {
            let stroke = number(max(0.25, min(0.9, s.fontSize / 44)))
            css += "body,body *{-webkit-text-stroke-width:\(stroke)px!important;-webkit-text-stroke-color:currentColor!important;}"
        }

        if dark {
            css += "body img,body svg image,body video,body picture,body canvas{filter:brightness(0.8) contrast(1.06);}"
        }

        css += "::selection{background-color:\(link)4D;}"
        css += "[data-rb-note]{display:inline-block!important;position:relative!important;width:0!important;height:0!important;margin:0!important;padding:0!important;border:0!important;line-height:0!important;vertical-align:baseline!important;-webkit-user-select:none!important;user-select:none!important;text-indent:0!important;float:none!important;}"
        css += "[data-rb-note]::after{content:''!important;position:absolute!important;left:-2px;top:-1.15em;width:7px;height:7px;padding:7px;margin:-7px;border-radius:50%;background-color:var(--rb-note,#FFD60A);background-clip:content-box;box-shadow:inset 0 0 0 7px transparent;-webkit-user-select:none;}"

        let alpha = dark ? 0.45 : 0.36
        for color in HighlightColor.allCases {
            let c = rgba(color, alpha)
            let strong = rgba(color, dark ? 0.95 : 0.9)
            css += "::highlight(rb-hl-\(color.rawValue)){background-color:\(c);}"
            css += "::highlight(rb-ul-\(color.rawValue)){text-decoration-line:underline;text-decoration-style:solid;text-decoration-thickness:2px;text-decoration-color:\(strong);text-underline-offset:3px;}"
            css += "::highlight(rb-st-\(color.rawValue)){text-decoration-line:line-through;text-decoration-style:solid;text-decoration-thickness:2px;text-decoration-color:\(strong);}"
        }
        let pen = rgba(pencil.defaultHighlightColor, dark ? 0.5 : 0.42)
        css += "::highlight(rb-pen){background-color:\(pen);}"
        css += "::highlight(rb-hover){text-decoration-line:underline;text-decoration-style:dotted;text-decoration-thickness:2px;text-decoration-color:\(link);text-underline-offset:3px;}"
        css += "::highlight(rb-search){background-color:\(dark ? "rgba(255,214,10,0.38)" : "rgba(255,214,10,0.5)");}"
        css += "::highlight(rb-search-cur){background-color:\(dark ? "rgba(255,159,10,0.85)" : "rgba(255,149,0,0.75)");color:#000000;}"
        css += "::highlight(rb-speech){background-color:\(link)2E;text-decoration-line:underline;text-decoration-thickness:2px;text-decoration-color:\(link);text-underline-offset:4px;}"
        css += "::highlight(rb-flash){background-color:\(dark ? "rgba(255,159,10,0.6)" : "rgba(255,149,0,0.5)");}"
        return css
    }

    private static func alignment(_ value: String) -> String {
        "body{text-align:\(value)!important;}body :is(p,li,dd,dt,blockquote,div,figcaption,address,section,article):not([data-rb-keep]){text-align:\(value)!important;}"
    }

    static func rgba(_ color: HighlightColor, _ alpha: Double) -> String {
        let c = color.rgb
        return "rgba(\(Int(c.red * 255)),\(Int(c.green * 255)),\(Int(c.blue * 255)),\(number(alpha)))"
    }

    static func number(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        return String(rounded)
    }
}
