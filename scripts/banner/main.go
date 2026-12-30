// Command banner writes the banner at the top of the README: a self-contained SVG with the
// name, a tagline and a terminal that types docs/assets/banner.txt, real output of rigz.
//
//	just banner
//
// runs it for both forms: docs/assets/banner.svg, and banner-narrow.svg for a phone.
//
// Every letter is a vector path taken from a TrueType font, so the banner looks the same for
// every reader, whatever fonts they have. The SVG has no script, no external reference and no
// web font, so GitHub shows it as an image.
//
// Motion: the finished frame is what shows without animation. Motion runs only under
// prefers-reduced-motion: no-preference, every animation runs a fixed number of times, and all
// of it stops within motionEnd seconds. A renderer that does not animate, and a reader who
// asked for less motion, see the finished terminal.
//
// The transcript: a line that starts with "$ " is a command and is typed; a blank line is a
// short gap. The two status marks that rigz prints as emoji are drawn here as shapes, two
// cells wide as a terminal shows them. The banner fails, and draws nothing wrong, when a
// character is missing from the font, a line does not fit, or the motion would run too long.
//
// The font is MesloLGS NF (Apache License 2.0), the files that the module tool-omz pins:
// `rigz pkg fetch meslo-regular -m tool-omz` prints the path of the checked file. This program
// is a module of its own, so that the binary of rigz does not depend on a font library.
package main

import (
	"crypto/sha256"
	"flag"
	"fmt"
	"os"
	"regexp"
	"strings"

	"golang.org/x/image/font"
	"golang.org/x/image/font/sfnt"
	"golang.org/x/image/math/fixed"
)

// WCAG 2.2.2: motion that starts on its own stops within 5 seconds.
const motionEnd = 4.95

const (
	title   = "rigz"
	prompt  = "$"
	tagline = "set up · check · repair"
	systems = "macOS · Linux · WSL2"
	window  = "rigz doctor"
	label   = "rigz banner. A terminal runs rigz doctor, which reports two modules as ok and one fault, " +
		"tool-zoxide, with the command that repairs it. Then rigz doctor --fix repairs that module, " +
		"and all three modules are ok."
)

var colors = map[string]string{
	"bg": "#07090d", "panel": "#0d1117", "line": "#1b2330", "fg": "#e6edf3", "dim": "#7d8896",
	"accent": "#38f5b0", "accent2": "#5b8cff", "accent3": "#c084fc", "ok": "#2ea043", "bad": "#f85149",
}

// styles colour an output line; the first match wins.
var styles = []struct {
	match *regexp.Regexp
	color string
}{
	{regexp.MustCompile(`^\s+fix: `), "accent2"},
	{regexp.MustCompile(`^==> `), "dim"},
	{regexp.MustCompile(`^Repair what `), "dim"},
	{regexp.MustCompile(`: \d+ ok\.$`), "accent"},
	{regexp.MustCompile(`\d+ failed`), "bad"},
}

// marks are the characters that the font does not draw: each is a shape, two cells wide.
var marks = map[rune]string{'✅': "ok", '❌': "bad"}

type layout struct {
	w, h           float64
	wordX, wordY   float64 // the baseline of the name
	wordSize       float64
	tagX, tagY     float64
	sysX, sysY     float64
	termX, termW   float64
	termTop, termH float64 // termH 0: as tall as the content, centred in h
}

var layouts = map[string]layout{
	"wide":   {w: 1280, h: 420, wordX: 64, wordY: 200, wordSize: 96, tagX: 68, tagY: 252, sysX: 68, sysY: 286, termX: 572, termW: 660},
	"narrow": {w: 720, h: 520, wordX: 32, wordY: 84, wordSize: 60, tagX: 300, tagY: 60, sysX: 300, sysY: 88, termX: 30, termW: 660, termTop: 124},
}

type face struct {
	f    *sfnt.Font
	upm  float64
	adv  float64 // in font units; the font is monospace
	name string
}

func die(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "banner: "+format+"\n", a...)
	os.Exit(1)
}

func load(path string) *face {
	raw, err := os.ReadFile(path)
	if err != nil {
		die("no font at %q: pass -regular and -bold (rigz pkg fetch meslo-regular -m tool-omz)", path)
	}
	f, err := sfnt.Parse(raw)
	if err != nil {
		die("%s: %v", path, err)
	}
	var b sfnt.Buffer
	upm := f.UnitsPerEm()
	i, err := f.GlyphIndex(&b, 'M')
	if err != nil || i == 0 {
		die("%s has no glyph for M", path)
	}
	adv, err := f.GlyphAdvance(&b, i, fixed.I(int(upm)), font.HintingNone)
	if err != nil {
		die("%s: %v", path, err)
	}
	return &face{f: f, upm: float64(upm), adv: float64(adv) / 64, name: path}
}

func num(v float64) string {
	s := fmt.Sprintf("%.1f", v)
	s = strings.TrimSuffix(s, ".0")
	if s == "-0" {
		return "0"
	}
	return s
}

// cells is the width of text in cells of the terminal: a mark takes two.
func cells(text string) int {
	n := 0
	for _, r := range text {
		if _, ok := marks[r]; ok {
			n += 2
		} else {
			n++
		}
	}
	return n
}

func (fc *face) cell(size float64) float64 { return fc.adv * size / fc.upm }

func (fc *face) width(text string, size float64) float64 { return float64(cells(text)) * fc.cell(size) }

// path is the outline of text with its baseline at (x, y). A mark leaves two empty cells.
func (fc *face) path(text string, x, y, size float64) string {
	var b sfnt.Buffer
	var sb strings.Builder
	s := size / fc.upm
	px := func(p fixed.Point26_6, cx float64) string {
		return num(cx+float64(p.X)/64*s) + " " + num(y+float64(p.Y)/64*s)
	}
	cx := x
	for _, r := range text {
		if _, ok := marks[r]; ok {
			cx += 2 * fc.cell(size)
			continue
		}
		if r != ' ' {
			i, err := fc.f.GlyphIndex(&b, r)
			if err != nil || i == 0 {
				die("%s has no glyph for %q in %q: use a font that covers it, or change the text", fc.name, r, text)
			}
			segs, err := fc.f.LoadGlyph(&b, i, fixed.I(int(fc.upm)), nil)
			if err != nil {
				die("%s: glyph %q: %v", fc.name, r, err)
			}
			for _, sg := range segs {
				switch sg.Op {
				case sfnt.SegmentOpMoveTo:
					sb.WriteString("M" + px(sg.Args[0], cx))
				case sfnt.SegmentOpLineTo:
					sb.WriteString("L" + px(sg.Args[0], cx))
				case sfnt.SegmentOpQuadTo:
					sb.WriteString("Q" + px(sg.Args[0], cx) + " " + px(sg.Args[1], cx))
				case sfnt.SegmentOpCubeTo:
					sb.WriteString("C" + px(sg.Args[0], cx) + " " + px(sg.Args[1], cx) + " " + px(sg.Args[2], cx))
				}
			}
			sb.WriteString("Z")
		}
		cx += fc.cell(size)
	}
	return sb.String()
}

// mark draws one status mark in the two cells that start at x, on the line with baseline y.
func mark(kind string, x, y, size, cell float64) string {
	s := size * 0.92
	left, top := x+(2*cell-s)/2, y-size*0.86
	if kind == "ok" {
		return fmt.Sprintf(`<rect x="%s" y="%s" width="%s" height="%s" rx="%s" fill="%s"/><path d="M%s %sl%s %sl%s %s" fill="none" stroke="#fff" stroke-width="%s" stroke-linecap="round" stroke-linejoin="round"/>`,
			num(left), num(top), num(s), num(s), num(s*0.2), colors["ok"],
			num(left+s*0.24), num(top+s*0.54), num(s*0.2), num(s*0.2), num(s*0.34), num(-s*0.44), num(s*0.14))
	}
	a, b := s*0.16, s*0.84
	return fmt.Sprintf(`<path d="M%s %sL%s %sM%s %sL%s %s" fill="none" stroke="%s" stroke-width="%s" stroke-linecap="round"/>`,
		num(left+a), num(top+a), num(left+b), num(top+b), num(left+b), num(top+a), num(left+a), num(top+b), colors["bad"], num(s*0.2))
}

func esc(s string) string {
	return strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;").Replace(s)
}

func main() {
	form := flag.String("form", "wide", "wide or narrow")
	regPath := flag.String("regular", "", "the regular .ttf file")
	boldPath := flag.String("bold", "", "the bold .ttf file")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "usage: banner -regular <ttf> -bold <ttf> [-form wide|narrow] <transcript.txt> <out.svg>")
	}
	flag.Parse()
	L, ok := layouts[*form]
	if flag.NArg() != 2 || !ok || *regPath == "" || *boldPath == "" {
		flag.Usage()
		os.Exit(2)
	}
	raw, err := os.ReadFile(flag.Arg(0))
	if err != nil {
		die("%v", err)
	}
	reg, bold := load(*regPath), load(*boldPath)
	lines := strings.Split(strings.TrimRight(string(raw), "\n"), "\n")
	C := colors

	var out []string
	add := func(format string, a ...any) { out = append(out, fmt.Sprintf(format, a...)) }
	// The drift test compares this with the transcript, so a changed transcript cannot ship
	// with an old picture.
	add("<!-- transcript sha256:%x -->", sha256.Sum256(raw))
	add(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %[1]s %[2]s" width="%[1]s" height="%[2]s" role="img" aria-label="%[3]s">`, num(L.w), num(L.h), esc(label))
	styleAt := len(out)
	add(`<defs>
<linearGradient id="word" x1="0" x2="1"><stop offset="0" stop-color="%[1]s"/><stop offset=".5" stop-color="%[2]s"/><stop offset="1" stop-color="%[3]s"/></linearGradient>
<linearGradient id="shine" x1="0" x2="1"><stop offset="0" stop-color="#fff" stop-opacity="0"/><stop offset=".5" stop-color="#fff" stop-opacity=".55"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></linearGradient>
<radialGradient id="g1" cx=".12" cy=".1" r=".6"><stop offset="0" stop-color="%[1]s" stop-opacity=".22"/><stop offset="1" stop-color="%[1]s" stop-opacity="0"/></radialGradient>
<radialGradient id="g2" cx=".95" cy="1" r=".7"><stop offset="0" stop-color="%[3]s" stop-opacity=".22"/><stop offset="1" stop-color="%[3]s" stop-opacity="0"/></radialGradient>
<pattern id="grid" width="32" height="32" patternUnits="userSpaceOnUse"><path d="M32 0H0V32" fill="none" stroke="%[4]s" opacity=".55"/></pattern>
<clipPath id="card"><rect width="%[5]s" height="%[6]s" rx="22"/></clipPath>
<filter id="soft" x="-20%%" y="-20%%" width="140%%" height="140%%"><feGaussianBlur stdDeviation="18"/></filter>
</defs>`, C["accent"], C["accent2"], C["accent3"], C["line"], num(L.w), num(L.h))
	add(`<g clip-path="url(#card)">`)
	add(`<rect width="%s" height="%s" fill="%s"/>`, num(L.w), num(L.h), C["bg"])
	add(`<rect width="%s" height="%s" fill="url(#grid)"/>`, num(L.w), num(L.h))
	add(`<rect class="glow" width="%s" height="%s" fill="url(#g1)"/>`, num(L.w), num(L.h))
	add(`<rect class="glow" width="%s" height="%s" fill="url(#g2)" style="animation-delay:.8s"/>`, num(L.w), num(L.h))

	// The name: the prompt in the accent colour, then the title in the gradient.
	ws := L.wordSize
	add(`<path d="%s" fill="%s"/>`, bold.path(prompt, L.wordX, L.wordY, ws), C["accent"])
	word := bold.path(title, L.wordX+bold.width(prompt+" ", ws), L.wordY, ws)
	add(`<path d="%s" fill="url(#word)"/>`, word)
	add(`<defs><clipPath id="wordclip"><path d="%s"/></clipPath></defs>`, word)
	add(`<g clip-path="url(#wordclip)"><rect class="sheen" x="%s" y="%s" width="160" height="%s" fill="url(#shine)" opacity=".5"/></g>`, num(L.wordX), num(L.wordY-ws), num(ws*1.3))
	add(`<path d="%s" fill="%s"/>`, reg.path(tagline, L.tagX, L.tagY, 24), C["fg"])
	add(`<path d="%s" fill="%s"/>`, reg.path(systems, L.sysX, L.sysY, 17), C["dim"])
	add(`<rect x="%s" y="%s" width="64" height="3" rx="1.5" fill="url(#word)"/>`, num(L.sysX), num(L.sysY+20))

	// The terminal: as tall as its content.
	const size, lh = 13.5, 19.5
	body := lh // the closing prompt
	for _, l := range lines {
		if strings.TrimSpace(l) == "" {
			body += lh * 0.55
		} else {
			body += lh
		}
	}
	tx, tw := L.termX, L.termW
	th := float64(int(56 + body - lh + 16 + 0.5))
	ty := L.termTop
	if ty == 0 {
		ty = float64(int((L.h - th) / 2))
	}
	if ty < 12 || ty+th > L.h-12 {
		die("the transcript is taller than the banner: abridge it")
	}
	add(`<rect x="%s" y="%s" width="%s" height="%s" rx="18" fill="%s" opacity=".07" filter="url(#soft)"/>`, num(tx-6), num(ty-2), num(tw+12), num(th+12), C["accent"])
	add(`<rect x="%s" y="%s" width="%s" height="%s" rx="12" fill="%s" stroke="%s"/>`, num(tx), num(ty), num(tw), num(th), C["panel"], C["line"])
	add(`<path d="M%s %sh%s" stroke="%s"/>`, num(tx), num(ty+32), num(tw), C["line"])
	for i, c := range []string{"#ff5f57", "#febc2e", "#28c840"} {
		add(`<circle cx="%s" cy="%s" r="5.5" fill="%s"/>`, num(tx+18+float64(i)*18), num(ty+16), c)
	}
	add(`<path d="%s" fill="%s"/>`, reg.path(window, tx+tw/2-reg.width(window, 12)/2, ty+20, 12), C["dim"])

	x0, y, t := tx+20, ty+56, 0.4
	delay := func() string { return fmt.Sprintf(` style="animation-delay:%.2fs"`, t) }
	for _, text := range lines {
		if strings.TrimSpace(text) == "" {
			y += lh * 0.55
			continue
		}
		if reg.width(text, size) > tw-40 {
			die("%q is wider than the terminal: %d cells fit", text, int((tw-40)/reg.cell(size)))
		}
		if cmd, isCmd := strings.CutPrefix(text, "$ "); isCmd {
			add(`<path class="t" d="%s" fill="%s"%s/>`, reg.path("$ ", x0, y, size), C["accent"], delay())
			cx := x0 + reg.width("$ ", size)
			t += 0.15
			// 0.06 s a character, faster for a long command: at most 1.5 s.
			step := min(0.06, 1.5/float64(max(1, len(cmd))))
			for _, ch := range cmd {
				if ch != ' ' {
					add(`<path class="t" d="%s" fill="%s"%s/>`, reg.path(string(ch), cx, y, size), C["fg"], delay())
				}
				cx += reg.cell(size)
				t += step
			}
			t += 0.25
		} else {
			color := C["fg"]
			for _, st := range styles {
				if st.match.MatchString(text) {
					color = C[st.color]
					break
				}
			}
			var shapes strings.Builder
			col := 0
			for _, r := range text {
				if kind, isMark := marks[r]; isMark {
					shapes.WriteString(mark(kind, x0+float64(col)*reg.cell(size), y, size, reg.cell(size)))
					col += 2
				} else {
					col++
				}
			}
			add(`<g class="t"%s><path d="%s" fill="%s"/>%s</g>`, delay(), reg.path(text, x0, y, size), color, shapes.String())
			t += 0.08
		}
		y += lh
	}
	// The prompt and the cursor after the last line.
	add(`<path class="t" d="%s" fill="%s"%s/>`, reg.path("$ ", x0, y, size), C["accent"], delay())
	add(`<g class="t"%s><rect class="cur"%s x="%s" y="%s" width="8" height="%s" fill="%s"/></g>`, delay(), delay(), num(x0+reg.width("$ ", size)), num(y-size+2), num(size+2), C["accent"])
	add("</g>")
	add(`<rect x=".5" y=".5" width="%s" height="%s" rx="22" fill="none" stroke="%s"/>`, num(L.w-1), num(L.h-1), C["line"])
	add("</svg>")

	if t > motionEnd-1 {
		die("the terminal finishes at %.1fs, so the motion cannot stop by %.2fs: abridge the transcript", t, motionEnd)
	}
	blinks := int(motionEnd - t)
	ends := max(t+float64(blinks), 0.3+2.2, 0.8+3.6)
	style := fmt.Sprintf(`<style>
.sheen{transform:translateX(-520px)}
.glow{opacity:.55}
@media (prefers-reduced-motion:no-preference){
.t{animation:wait .01s linear backwards}
.cur{animation:blink 1s steps(1) %d}
.sheen{animation:sheen 2.2s ease-in-out .3s 1 backwards}
.glow{animation:pulse 3.6s ease-in-out}
}
@keyframes wait{from,to{opacity:0}}
@keyframes blink{50%%{opacity:0}}
@keyframes sheen{from{transform:translateX(-520px)}to{transform:translateX(520px)}}
@keyframes pulse{50%%{opacity:.9}}
</style>`, blinks)
	out = append(out[:styleAt], append([]string{style}, out[styleAt:]...)...)

	svg := strings.Join(out, "\n") + "\n"
	if err := os.WriteFile(flag.Arg(1), []byte(svg), 0o644); err != nil {
		die("%v", err)
	}
	fmt.Printf("%s: %d KiB; terminal done at %.1fs; all motion stops at %.1fs; terminal text at a 360 px wide image: %.1f px\n",
		flag.Arg(1), len(svg)/1024, t, ends, size*360/L.w)
}
