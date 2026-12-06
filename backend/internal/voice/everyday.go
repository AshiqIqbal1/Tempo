package voice

import (
	"slices"
	"strings"
)

// everydayPhrases are what a person says to an assistant that is not a request
// for music: thanks, hello, goodbye, "never mind". In voice mode a sentence with
// no play word is tried as the name of a song, and a library may well have a song
// called "Thank You" or "Goodbye". These phrases are never tried: said alone they
// go to the assistant, which can answer them.
//
// The list is short on purpose, and it is the whole list: a phrase that is not
// here is read like any other sentence. It only ever applies to a sentence with
// no play word. "play thank you" and "put on goodbye" still play the song, in
// either mode, because the play word says what was meant.
//
// A sentence made of several of these is also everyday ("okay thanks", "no thank
// you", "hey tempo, never mind"). A sentence with any other word in it is not
// ("thank you for the music", "stop me now").
//
// Each phrase is written the way normalize writes a sentence: lower case, with no
// punctuation or apostrophes ("youre welcome").
var everydayPhrases = []string{
	// Answers.
	"okay", "ok", "alright", "yes", "yeah", "yep", "yup", "no", "nope", "sure", "cool",
	// Manners.
	"please", "thanks", "thank you", "thanks a lot", "thanks so much", "thank you very much",
	"sorry", "im sorry", "excuse me", "youre welcome",
	// Hello and goodbye.
	"hello", "hi", "hey", "hello there", "hi there", "hey there",
	"good morning", "good afternoon", "good evening", "good night",
	"goodbye", "bye", "bye bye", "see you", "see you later",
	// Stopping.
	"stop", "cancel", "never mind", "nevermind", "forget it", "wait",
	// Talking to the assistant.
	"tempo", "hey tempo", "ok tempo", "okay tempo", "help", "how are you", "whats up", "who are you", "what can you do",
}

// everydayByFirst has the phrases as words, by their first word.
var everydayByFirst = func() map[string][][]string {
	m := map[string][][]string{}
	for _, p := range everydayPhrases {
		words := strings.Fields(p)
		m[words[0]] = append(m[words[0]], words)
	}
	return m
}()

// everyday reports whether t, a sentence as normalize writes it, is made of
// everyday phrases alone.
func everyday(t string) bool {
	words := strings.Fields(t)
	if len(words) == 0 {
		return false
	}
	// reach[i] is true when the first i words are made of phrases.
	reach := make([]bool, len(words)+1)
	reach[0] = true
	for i := range words {
		if !reach[i] {
			continue
		}
		for _, p := range everydayByFirst[words[i]] {
			if i+len(p) <= len(words) && slices.Equal(words[i:i+len(p)], p) {
				reach[i+len(p)] = true
			}
		}
	}
	return reach[len(words)]
}
