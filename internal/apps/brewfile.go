package apps

import (
	"fmt"
	"sort"
	"strings"
)

// BlockEnd closes the block of the Brewfile that is generated from the catalog.
const BlockEnd = "# <<< curated desktop apps <<<"

// BlockBegin opens that block.
func BlockBegin(system string) string {
	return fmt.Sprintf("# >>> curated desktop apps (generated from modules/apps/data/apps.%s.json by 'rigz apps bundle -g'; do not edit) >>>", system)
}

var sectionTitles = map[string][]string{
	"macos": {"Developer Desktop Apps", "Productivity & Window/Display Utilities", "Communication & Media", "Other Desktop Apps"},
	"linux": {"Developer Desktop Apps (Windows Host via winget & WSLg .deb)", "Productivity & Utilities (Windows Host via winget)", "Communication & Media (Windows Host via winget)", "Other Desktop Apps"},
}

func section(category string) int {
	switch category {
	case "dev":
		return 0
	case "productivity", "utility":
		return 1
	case "communication", "media":
		return 2
	}
	return 3
}

// Block is the text between the two markers: one section for each group of
// categories. On macOS it holds the casks and then the App Store apps, which
// "brew bundle" installs; an app from a pinned disk image has no formula and is
// left out. On Linux every line is a comment that names the app, because
// Linuxbrew installs none of them.
func (c *Catalog) Block() string {
	type line struct {
		order         int
		sortKey, text string
	}
	sections := map[int][]line{}
	for _, a := range c.brewApps() {
		var l line
		switch {
		case c.System == "macos" && a.Source == "cask":
			l = line{0, a.Package, fmt.Sprintf("cask %q", a.Package)}
		case c.System == "macos" && a.Source == "mas":
			l = line{1, a.Package, fmt.Sprintf("mas %q, id: %s", strings.TrimSuffix(a.Bundle, ".app"), a.Package)}
		case c.System == "linux":
			l = line{0, a.Package, fmt.Sprintf("# %s %q # %s: %s", a.Source, a.Package, a.Key, a.Bundle)}
		default:
			continue
		}
		sections[section(a.Category)] = append(sections[section(a.Category)], l)
	}
	var parts []string
	for sec := 0; sec < 4; sec++ {
		lines := sections[sec]
		if len(lines) == 0 {
			continue
		}
		sort.SliceStable(lines, func(i, j int) bool {
			if lines[i].order != lines[j].order {
				return lines[i].order < lines[j].order
			}
			return lines[i].sortKey < lines[j].sortKey
		})
		text := []string{"# ── " + sectionTitles[c.System][sec] + " ──"}
		for _, l := range lines {
			text = append(text, l.text)
		}
		parts = append(parts, strings.Join(text, "\n"))
	}
	return strings.Join(parts, "\n\n")
}

// Render gives the Brewfile with the block of the catalog in it: between the
// markers when they are there, and at the end when they are not.
func (c *Catalog) Render(brewfile string) string {
	begin, block := BlockBegin(c.System), c.Block()
	lines := strings.Split(strings.TrimSuffix(brewfile, "\n"), "\n")
	var out []string
	found, skip := false, false
	for _, l := range lines {
		switch {
		case l == begin:
			found, skip = true, true
			out = append(out, l, block)
		case l == BlockEnd && skip:
			skip = false
			out = append(out, l)
		case !skip:
			out = append(out, l)
		}
	}
	if !found {
		out = append(lines, "", begin, block, BlockEnd)
	}
	return strings.Join(out, "\n") + "\n"
}

// BrewfileProblems compares a Brewfile with the catalog: the block must be the
// one that the catalog gives, and no retired app may be in the file.
func (c *Catalog) BrewfileProblems(brewfile string) []string {
	var out []string
	for _, r := range c.Retired {
		if strings.Contains(brewfile, fmt.Sprintf("%q", r.Package)) {
			out = append(out, fmt.Sprintf("retired app %s (%s) is still in %s", r.Key, r.Package, c.Brewfile))
		}
	}
	if c.Render(brewfile) != brewfile {
		out = append(out, fmt.Sprintf("%s is out of sync with the catalog: run rigz apps bundle -g", c.Brewfile))
	}
	return out
}
