package voice

import "strings"

// phoneticKey writes a phrase the way it sounds, loosely, so that spellings of
// one sound meet: "munbe vaa", "moonbay vaa" and "mumbai va" all give the same
// key. It is made for names written in English letters from other languages
// (Tamil, Hindi, Arabic) and for what a speech recognizer makes of them, and it
// is deliberately loose: two names with one key are the same to the ear, and
// the resolver still weighs them against each other.
//
// The rules, applied to each word:
//   - ph is f, ck is k, c is k (s before e, i or y), q is k (kv before u),
//     x is ks, z is s, w is v, and sh and ch are s;
//   - an aspirate (th, dh, bh, kh, gh, jh) is its first letter, and a silent
//     h after the first letter is dropped, as is the gh of "night";
//   - a run of vowels is one vowel: ee, ea and ie are i, ai and ei are e, oo,
//     ou and ui are u, au is o, and y is a vowel (i);
//   - a doubled letter is one, and n before b or p is m (Munbe, Mumbai).
//
// Vowels are kept apart from each other (bat and but differ), because a key
// with no vowels matches far too many names.
func phoneticKey(t *text) string {
	var b strings.Builder
	for _, w := range t.words {
		b.WriteString(wordKey(w))
	}
	return b.String()
}

// softWordKey is wordKey of a word without the h that starts it before a vowel:
// "hey" is "ay", "hai" is "ai", and a Tamil word written with that h ("hayyo" for
// "ayyo") has no such sound. It is a second key, compared only for being equal,
// so that a name and the way it was heard meet when all that differs is that h.
// The ordinary key keeps the h, and so keeps the edits it allows, which are
// counted from the length of the key.
func softWordKey(w string) string {
	if len(w) > 1 && w[0] == 'h' && (isVowel(rune(w[1])) || w[1] == 'y') {
		w = w[1:]
	}
	return wordKey(w)
}

// looseKey is a word key with the sounds that Tamil spellings and recognizers
// swap folded together: the script has one letter for each of d and t, b and p,
// g and k, so "nedu", "netu" and "nethu" are one word in it, and "tr" is a t
// ("netru" is how "nethu" is written in the formal word). It is a third key,
// compared only for being equal, and scores under the other two: a word that
// differs from another in nothing more is a guess, not a match.
func looseKey(key string) string {
	r := make([]rune, 0, len(key))
	for _, c := range key {
		switch c {
		case 'd':
			c = 't'
		case 'b':
			c = 'p'
		case 'g':
			c = 'k'
		case 'r':
			// A t before r is the t of "tr": "netru" is "netu".
			if n := len(r); n > 0 && r[n-1] == 't' {
				continue
			}
		}
		if n := len(r); n > 0 && r[n-1] == c {
			continue
		}
		r = append(r, c)
	}
	return string(r)
}

func isVowel(r rune) bool {
	switch r {
	case 'a', 'e', 'i', 'o', 'u':
		return true
	}
	return false
}

func wordKey(w string) string {
	r := []rune(w)
	out := make([]rune, 0, len(r))
	for i := 0; i < len(r); {
		c := r[i]
		var next rune
		if i+1 < len(r) {
			next = r[i+1]
		}
		switch {
		case isVowel(c) || c == 'y':
			var run []rune
			j := i
			for ; j < len(r) && (isVowel(r[j]) || r[j] == 'y'); j++ {
				v := r[j]
				if v == 'y' {
					v = 'i'
				}
				run = append(run, v)
			}
			out = append(out, vowelClass(run))
			i = j
		case c == 'p' && next == 'h':
			out = append(out, 'f')
			i += 2
		case (c == 's' || c == 'c') && next == 'h':
			out = append(out, 's')
			i += 2
		case c == 'c' && next == 'k':
			out = append(out, 'k')
			i += 2
		case c == 'c':
			if next == 'e' || next == 'i' || next == 'y' {
				out = append(out, 's')
			} else {
				out = append(out, 'k')
			}
			i++
		case c == 'q':
			out = append(out, 'k')
			i++
			if next == 'u' {
				out = append(out, 'v')
				i++
			}
		case c == 'x':
			out = append(out, 'k', 's')
			i++
		case c == 'z':
			out = append(out, 's')
			i++
		case c == 'w':
			out = append(out, 'v')
			i++
		case c == 'g' && next == 'h':
			// The gh of "night" is silent; the gh of "ghar" is a g.
			if len(out) == 0 || out[len(out)-1] != 'i' {
				out = append(out, 'g')
			}
			i += 2
		case next == 'h' && strings.ContainsRune("tdbkj", c):
			out = append(out, c)
			i += 2
		case c == 'h':
			if len(out) == 0 {
				out = append(out, 'h')
			}
			i++
		default:
			out = append(out, c)
			i++
		}
	}
	key := make([]rune, 0, len(out))
	for i, c := range out {
		if i > 0 && c == out[i-1] {
			continue
		}
		key = append(key, c)
	}
	for i := 0; i+1 < len(key); i++ {
		if key[i] == 'n' && (key[i+1] == 'b' || key[i+1] == 'p') {
			key[i] = 'm'
		}
	}
	return string(key)
}

// vowelClass is the one vowel a run of vowels stands for.
func vowelClass(run []rune) rune {
	s := string(run)
	for _, p := range []struct{ prefix, to string }{
		{"ee", "i"}, {"ea", "i"}, {"ie", "i"}, {"ii", "i"},
		{"ei", "e"}, {"ai", "e"},
		{"oo", "u"}, {"ou", "u"}, {"ui", "u"}, {"uu", "u"},
		{"au", "o"}, {"oa", "o"}, {"oi", "o"},
	} {
		if strings.HasPrefix(s, p.prefix) {
			return rune(p.to[0])
		}
	}
	return run[0]
}
