<img src="VoiceInk/Assets.xcassets/AppIcon.appiconset/256-mac.png" width="128" height="128" alt="">

# reo

*reo* is the Māori word for voice, language and speech.

Dictation for macOS. Press a shortcut, speak, and reo writes the text into the app you are using. Speech recognition and text correction can both run entirely on your Mac.

reo is a modified version of [VoiceInk](https://github.com/Beingpax/VoiceInk) by Prakash Joshi Pax, changed since November 2026 and published under the same license, the [GNU GPL v3](LICENSE). It is not affiliated with VoiceInk, so please report reo's bugs here and not there.

**[Download](https://dev.stillworks.de/apps/)** (macOS 15 or later) · [Releases](https://github.com/danielscherber/reo/releases) · [All changes compared with VoiceInk](https://github.com/danielscherber/reo/compare/main...reo)

## What comes from VoiceInk

- Local speech models that transcribe without an internet connection
- Modes that switch by themselves depending on the app or website
- Text correction that can take the selected text and the screen into account
- Keyboard or mouse shortcuts, including push-to-talk
- Personal dictionary with your own terms and replacements
- Assistant mode for short spoken questions

## What reo adds

**Dictation**
- Small recorder pill with adjustable size
- Live text right at the cursor while you speak
- Input boost for quiet microphones, with a level meter that warns about clipping

**Recognition**
- Parakeet Redux and Phonon 2.5 as additional local models
- Your dictionary also helps Parakeet recognize names and technical terms
- Code names spoken as words are joined: "use audio capture" becomes `useAudioCapture`
- Shared folder for Whisper models and hints when new models appear

**Text correction**
- oMLX and Apple Intelligence as additional on-device providers, next to Ollama
- Ready-made German modes for AI and coding, terminal and e-mail
- With reo's German and coding prompts, your original text is kept if the AI invents content, drops most of it or swaps "du" and "Sie"
- Reconnects by itself when Ollama or oMLX starts later than reo

**Meetings**
- Records your microphone and the system audio as separate tracks in one file
- Transcripts with clock time and speaker ("me" or "others")
- Notices when a meeting starts and offers to record it

**Several Macs**
- Syncs dictionary, modes, prompts and settings through a folder you choose, such as iCloud or Nextcloud. Each Mac keeps its own choice of models.

## Build it yourself

`make local` creates a development build. See [BUILDING.md](BUILDING.md) for the requirements.

## License

[GNU General Public License v3.0](LICENSE), like VoiceInk.

## Acknowledgments

reo exists because Prakash Joshi Pax published [VoiceInk](https://github.com/Beingpax/VoiceInk) as open source. If you want the original with support, get it at [tryvoiceink.com](https://tryvoiceink.com).

### Core Technology
- [whisper.cpp](https://github.com/ggerganov/whisper.cpp) - High-performance inference of OpenAI's Whisper model
- [FluidAudio](https://github.com/FluidInference/FluidAudio) - Used for Parakeet model implementation
- [TranscribeCpp for Swift](https://github.com/Beingpax/Transcribe-cpp-swift) - SwiftPM distribution of [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp), used for local GGUF transcription models
- [SenseVoice Small](https://huggingface.co/FunAudioLLM/SenseVoiceSmall) by FunAudioLLM / Alibaba - Multilingual model available under the [FunASR Model Open Source License Agreement](https://github.com/modelscope/FunASR/blob/main/MODEL_LICENSE)

### Essential Dependencies
- [Sparkle](https://github.com/sparkle-project/Sparkle) - Keeping reo up to date
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) - User-customizable keyboard shortcuts
- [LaunchAtLogin](https://github.com/sindresorhus/LaunchAtLogin) - Launch at login functionality
- [MediaRemoteAdapter](https://github.com/ejbills/mediaremote-adapter) - Media playback control during recording
- [Zip](https://github.com/marmelroy/Zip) - File compression and decompression utilities
- [Swift Atomics](https://github.com/apple/swift-atomics) - Low-level atomic operations for thread-safe concurrent programming
