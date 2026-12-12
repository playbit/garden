// host/web/input.js: the window's keyboard and pointer, for Bedrock
// (docs/vzrun.md 1; bedrock/input.c). What vzrun's view sends on the input
// port the page sends on the same port, a vsock stream here (bedrock/port.c):
// an 8-byte evdev header, plus the layout and text on a key record.
// EV_SYN ends a report. Bedrock
// looks for the port when its line has window=1.
import { PORT_VSOCK } from "./gpu.js";

const PORT_INPUT = 0;
const PORT_KEY = 0x8001;
const KEY_NAMED = 0x110000;
const encoder = new TextEncoder();
const [EV_SYN, EV_KEY, EV_REL, EV_ABS] = [0, 1, 2, 3];
const [ABS_X, ABS_Y] = [0, 1];
const [REL_HWHEEL, REL_WHEEL] = [6, 8];
const BTN = [0x110, 0x111, 0x112]; // bits 0, 1, 2 of a pointer event's `buttons`: BTN_LEFT, BTN_RIGHT, BTN_MIDDLE
const KEY_META = [125, 126]; // KEY_LEFTMETA, KEY_RIGHTMETA
// Control, Shift, Alt and Meta, left and right, and Caps Lock.
const KEY_MODIFIERS = [29, 97, 42, 54, 56, 100, 125, 126, 58];
const AXIS_MAX = 32767;

// KeyboardEvent.code, a key's place whatever the layout, to KEY_*
// (linux/input-event-codes.h), as vzrun's table has the US layout's keys.
const KEYS = {
	Escape: 1, Digit1: 2, Digit2: 3, Digit3: 4, Digit4: 5, Digit5: 6, Digit6: 7, Digit7: 8,
	Digit8: 9, Digit9: 10, Digit0: 11, Minus: 12, Equal: 13, Backspace: 14, Tab: 15,
	KeyQ: 16, KeyW: 17, KeyE: 18, KeyR: 19, KeyT: 20, KeyY: 21, KeyU: 22, KeyI: 23, KeyO: 24,
	KeyP: 25, BracketLeft: 26, BracketRight: 27, Enter: 28, ControlLeft: 29,
	KeyA: 30, KeyS: 31, KeyD: 32, KeyF: 33, KeyG: 34, KeyH: 35, KeyJ: 36, KeyK: 37, KeyL: 38,
	Semicolon: 39, Quote: 40, Backquote: 41, ShiftLeft: 42, Backslash: 43,
	KeyZ: 44, KeyX: 45, KeyC: 46, KeyV: 47, KeyB: 48, KeyN: 49, KeyM: 50,
	Comma: 51, Period: 52, Slash: 53, IntlBackslash: 86, IntlRo: 89, IntlYen: 124, ShiftRight: 54, AltLeft: 56, Space: 57, CapsLock: 58,
	F1: 59, F2: 60, F3: 61, F4: 62, F5: 63, F6: 64, F7: 65, F8: 66, F9: 67, F10: 68,
	F11: 87, F12: 88, F13: 183, F14: 184, F15: 185, F16: 186, F17: 187, F18: 188,
	F19: 189, F20: 190, F21: 191, F22: 192, F23: 193, F24: 194,
	NumLock: 69, Numpad0: 82, Numpad1: 79, Numpad2: 80, Numpad3: 81, Numpad4: 75,
	Numpad5: 76, Numpad6: 77, Numpad7: 71, Numpad8: 72, Numpad9: 73, NumpadDecimal: 83,
	NumpadMultiply: 55, NumpadAdd: 78, NumpadSubtract: 74, NumpadDivide: 98, NumpadEqual: 117,
	NumpadComma: 121, ControlRight: 97, AltRight: 100, Home: 102, ArrowUp: 103, PageUp: 104,
	ArrowLeft: 105, ArrowRight: 106, End: 107, ArrowDown: 108, PageDown: 109, Insert: 110,
	Delete: 111, NumpadEnter: 96, MetaLeft: 125, MetaRight: 126,
};

// DOM key values name actions independently of the physical KeyboardEvent.code.
// Each of the remaining values is layout text, which on WebKit and Firefox can
// include both an uncombined dead-key accent and the following character.
const NAMED = {
	Escape: 1, Backspace: 14, Tab: 15, Enter: 28, CapsLock: 58,
	F1: 59, F2: 60, F3: 61, F4: 62, F5: 63, F6: 64, F7: 65, F8: 66,
	F9: 67, F10: 68, F11: 87, F12: 88, F13: 183, F14: 184, F15: 185, F16: 186, F17: 187,
	F18: 188, F19: 189, F20: 190, F21: 191, F22: 192, F23: 193, F24: 194, Home: 102, ArrowUp: 103, PageUp: 104,
	ArrowLeft: 105, ArrowRight: 106, End: 107, ArrowDown: 108, PageDown: 109,
	Insert: 110, Delete: 111,
};
const MODIFIER = { Shift: [42, 54], Control: [29, 97], Alt: [56, 100], Meta: [125, 126], AltGraph: [100, 100] };
// Action names with no Garden key binding. Some keyboards put these on a
// position whose usual action edits text (for example Backspace as Dead).
const OTHER_NAMES = new Set(`
	Unidentified Dead Process Compose Fn FnLock Hyper NumLock ScrollLock Super Symbol SymbolLock
	Clear Copy CrSel Cut EraseEof ExSel Paste Redo Undo Accept Again Attn Cancel ContextMenu
	Execute Find Help Pause Play Props Select ZoomIn ZoomOut BrightnessDown BrightnessUp Eject
	LogOff Power PowerOff PrintScreen Hibernate Standby WakeUp AllCandidates Alphanumeric CodeInput
	FinalMode GroupFirst GroupLast GroupNext GroupPrevious ModeChange NextCandidate NonConvert
	PreviousCandidate SingleCandidate HangulMode HanjaMode JunjaMode Eisu Hankaku Hiragana
	HiraganaKatakana KanaMode KanjiMode Katakana Romaji Zenkaku ZenkakuHankaku Convert
	ChannelDown ChannelUp Close MailForward MailReply MailSend New Open Print Save SpellCheck
	Key11 Key12 MediaFastForward MediaPause MediaPlay MediaPlayPause MediaRecord MediaRewind
	MediaStop MediaTrackNext MediaTrackPrevious AudioBalanceLeft AudioBalanceRight AudioBassBoostDown
	AudioBassBoostToggle AudioBassBoostUp AudioFaderFront AudioFaderRear AudioSurroundModeNext
	AudioTrebleDown AudioTrebleUp AudioVolumeDown AudioVolumeUp AudioVolumeMute MicrophoneToggle
	MicrophoneVolumeDown MicrophoneVolumeUp MicrophoneVolumeMute SpeechCorrectionList SpeechInputToggle
	LaunchApplication1 LaunchApplication2 LaunchCalendar LaunchContacts LaunchMail LaunchMediaPlayer
	LaunchMusicPlayer LaunchPhone LaunchScreenSaver LaunchSpreadsheet LaunchWebBrowser LaunchWebCam
	LaunchWordProcessor BrowserBack BrowserFavorites BrowserForward BrowserHome BrowserRefresh
	BrowserSearch BrowserStop AppSwitch Call Camera CameraFocus EndCall GoBack GoHome HeadsetHook
	LastNumberRedial Notification MannerMode VoiceDial
	TV TV3DMode TVAntennaCable TVAudioDescription TVAudioDescriptionMixDown TVAudioDescriptionMixUp
	TVContentsMenu TVDataService TVInput TVInputComponent1 TVInputComponent2 TVInputComposite1
	TVInputComposite2 TVInputHDMI1 TVInputHDMI2 TVInputHDMI3 TVInputHDMI4 TVInputVGA1
	TVMediaContext TVNetwork TVNumberEntry TVPower TVRadioService TVSatellite TVSatelliteBS
	TVSatelliteCS TVSatelliteToggle TVTerrestrialAnalog TVTerrestrialDigital TVTimer
	AVRInput AVRPower ColorF0Red ColorF1Green ColorF2Yellow ColorF3Blue ColorF4Grey ColorF5Brown
	ClosedCaptionToggle Dimmer DisplaySwap DVR Exit FavoriteClear0 FavoriteClear1 FavoriteClear2
	FavoriteClear3 FavoriteRecall0 FavoriteRecall1 FavoriteRecall2 FavoriteRecall3 FavoriteStore0
	FavoriteStore1 FavoriteStore2 FavoriteStore3 Guide GuideNextDay GuidePreviousDay Info InstantReplay
	Link ListProgram LiveContent Lock MediaApps MediaAudioTrack MediaLast MediaSkipBackward
	MediaSkipForward MediaStepBackward MediaStepForward MediaTopMenu NavigateIn NavigateNext NavigateOut
	NavigatePrevious NextFavoriteChannel NextUserProfile OnDemand Pairing PinPDown PinPMove PinPToggle
	PinPUp PlaySpeedDown PlaySpeedReset PlaySpeedUp RandomToggle RcLowBattery RecordSpeedNext RfBypass
	ScanChannelsToggle ScreenModeNext Settings SplitScreenToggle STBInput STBPower Subtitle Teletext
	VideoModeNext Wink ZoomToggle Soft1 Soft2 Soft3 Soft4
`.trim().split(/\s+/));

function layoutKey(event, code) {
	const key = event.key;
	if (Object.hasOwn(MODIFIER, key)) {
		const [left, right] = MODIFIER[key];
		return [KEY_NAMED + (event.location === 2 ? right : left), false];
	}
	if (Object.hasOwn(NAMED, key)) {
		return [KEY_NAMED + (key === "Enter" && code === 96 ? 96 : NAMED[key]), false];
	}
	if (!key || OTHER_NAMES.has(key) || /^F(?:2[5-9]|3[0-5])$/.test(key) || /\p{Cc}|\p{Cs}/u.test(key)) {
		return [KEY_NAMED, false];
	}
	const lower = [...key.toLowerCase()];
	return [lower.length === 1 ? lower[0].codePointAt(0) : KEY_NAMED, true];
}

export class InputHost {
	#canvas;
	#writer = null;
	#down = new Map(); // physical key to its last logical value
	#chord = new Set(); // those of them pressed while a Meta key was held
	#buttons = 0; // the buttons the guest has down, as a pointer event's `buttons`
	#pressed = false; // a press began on the canvas and a button, any one, is still down
	#presser = 0; // the pointerId of that press: Bedrock has one pointer
	#wheel = [0, 0]; // what is less than a pixel, kept for the next event

	constructor({ vsock, canvas }) {
		this.#canvas = canvas;
		vsock.listen(PORT_VSOCK + PORT_INPUT, (conn) => {
			this.#writer = conn.writable.getWriter();
		});
		canvas.tabIndex = 0;
		canvas.style.outline = "none";
		canvas.style.touchAction = "none";
		canvas.addEventListener("pointermove", (e) => this.#pointer(e, e.buttons));
		canvas.addEventListener("pointerdown", (e) => {
			this.#pointer(e, e.buttons);
			canvas.focus({ preventScroll: true }); // a scroll would move the canvas under the press
			canvas.setPointerCapture(e.pointerId);
		});
		canvas.addEventListener("pointerup", (e) => this.#pointer(e, e.buttons));
		canvas.addEventListener("pointercancel", (e) => this.#pointer(e, 0));
		canvas.addEventListener("contextmenu", (e) => e.preventDefault());
		canvas.addEventListener("wheel", (e) => this.#scroll(e), { passive: false });
		canvas.addEventListener("keydown", (e) => this.#key(e, e.repeat ? 2 : 1));
		canvas.addEventListener("keyup", (e) => this.#key(e, 0));
		// What is held goes up for the guest when the canvas loses the
		// keyboard: the releases go elsewhere.
		canvas.addEventListener("blur", () => {
			const up = [...this.#down].map(([code, logical]) => [PORT_KEY, code, 0, logical]);
			this.#down.clear();
			this.#chord.clear();
			for (let bit = 0; bit < BTN.length; bit++) {
				if (this.#buttons & (1 << bit)) {
					up.push([EV_KEY, BTN[bit], 0]);
				}
			}
			this.#buttons = 0;
			this.#pressed = false;
			if (up.length !== 0) {
				this.#report(up);
			}
		});
	}

	// The pointer on the axis, 0 to 32767 across the canvas.
	#at(e) {
		const box = this.#canvas.getBoundingClientRect();
		const axis = (v, size) => Math.max(0, Math.min(AXIS_MAX, Math.round((v / Math.max(1, size - 1)) * AXIS_MAX)));
		return [
			[EV_ABS, ABS_X, axis(e.clientX - box.left, box.width)],
			[EV_ABS, ABS_Y, axis(e.clientY - box.top, box.height)],
		];
	}

	// Where the pointer is, and each button whose state is not the guest's.
	// A pointer event says every button's state, and that is what is read:
	// a second button pressed while one is held comes as a move, with no
	// down or up of its own. A press counts when it is the canvas's: from
	// a pointerdown on it until no button is down, whichever buttons those
	// are. A button that went down elsewhere and is dragged across the
	// canvas is not, and nor is one pressed on the canvas while that one is
	// still held: it comes as a move, and no pointerdown says it began here.
	// The input port has one pointer, so while a press lasts it is the
	// pointer that pressed and no other: a second finger put down and
	// lifted during a drag would otherwise say the button up and end it.
	#pointer(e, buttons) {
		if (this.#pressed && e.pointerId !== this.#presser) {
			return;
		}
		const records = this.#at(e);
		if (e.type === "pointerdown") {
			this.#pressed = true;
			this.#presser = e.pointerId;
		}
		for (let bit = 0; bit < BTN.length; bit++) {
			const mask = 1 << bit;
			if (buttons & mask & ~this.#buttons && this.#pressed) {
				records.push([EV_KEY, BTN[bit], 1]);
				this.#buttons |= mask;
			} else if (this.#buttons & mask & ~buttons) {
				records.push([EV_KEY, BTN[bit], 0]);
				this.#buttons &= ~mask;
			}
		}
		if (buttons === 0) {
			this.#pressed = false;
		}
		this.#report(records);
	}

	// The distance the content is to move, in the screen's pixels, on both
	// axes as vzrun's view sends it (host/macos/main.swift): the opposite of
	// the browser's delta, which is how far the view is to move over the
	// content. A delta in lines is 40 CSS pixels a line, Bedrock's notch
	// (bedrock/input.c), and one in pages the canvas's height; the screen's
	// pixels to a CSS pixel are the surface's (host/web/gpu.js, Surface.now).
	#scroll(e) {
		e.preventDefault();
		const scale = globalThis.devicePixelRatio || 1;
		const unit = e.deltaMode === 1 ? 40 : e.deltaMode === 2 ? this.#canvas.clientHeight : 1;
		const records = [];
		[-e.deltaX, -e.deltaY].forEach((delta, i) => {
			this.#wheel[i] += delta * unit * scale;
			const whole = Math.trunc(this.#wheel[i]);
			this.#wheel[i] -= whole;
			if (whole !== 0) {
				records.push([EV_REL, i === 0 ? REL_HWHEEL : REL_WHEEL, whole]);
			}
		});
		if (records.length !== 0) {
			this.#report(records);
		}
	}

	#key(e, value) {
		const code = KEYS[e.code];
		if (code === undefined) {
			return; // a key the table lacks is dropped
		}
		e.preventDefault();
		if (value === 0 && !this.#down.has(code)) {
			return; // a release only of what the guest has down
		}
		if (value === 2 && !this.#down.has(code)) {
			value = 1; // a repeat of a key the guest has up, as after its chord's release: a press
		}
		const [resolved, printable] = layoutKey(e, code);
		const logical = value === 0 ? this.#down.get(code) : resolved;
		const shortcut = e.metaKey || (e.ctrlKey && !e.getModifierState("AltGraph"));
		const bytes = value && printable && !shortcut && !e.isComposing ? encoder.encode(e.key) : [];
		const records = [[PORT_KEY, code, value, logical, bytes.length <= 32 ? bytes : []]];
		if (value === 0) {
			this.#down.delete(code);
			this.#chord.delete(code);
		} else {
			this.#down.set(code, logical);
			// A modifier's own release does come while Command is held.
			if (e.metaKey && !KEY_MODIFIERS.includes(logical - KEY_NAMED)) {
				this.#chord.add(code);
			}
		}
		// A browser on a Mac sends no keyup for a key released while Command
		// is held, as AppKit sends a window none (docs/vzrun.md 1): when the
		// last Command goes up, the keys of its chords go up for the guest.
		if (value === 0 && KEY_META.includes(logical - KEY_NAMED)
			&& ![...this.#down.values()].some((key) => KEY_META.includes(key - KEY_NAMED))) {
			for (const held of this.#chord) {
				records.push([PORT_KEY, held, 0, this.#down.get(held)]);
				this.#down.delete(held);
			}
			this.#chord.clear();
		}
		this.#report(records);
	}

	#report(records) {
		if (this.#writer === null) {
			return;
		}
		const length = records.reduce((n, [type]) => n + (type === PORT_KEY ? 52 : 8), 8);
		const bytes = new DataView(new ArrayBuffer(length));
		let offset = 0;
		for (const [type, code, value, logical, text = []] of records) {
			bytes.setUint16(offset, type, true);
			bytes.setUint16(offset + 2, code, true);
			bytes.setInt32(offset + 4, value, true);
			offset += 8;
			if (type === PORT_KEY) {
				// A browser supplies no native clipboard ticket.
				bytes.setUint32(offset + 4, logical, true);
				bytes.setUint32(offset + 8, text.length, true);
				new Uint8Array(bytes.buffer, offset + 12, text.length).set(text);
				offset += 44;
			}
		}
		bytes.setUint16(offset, EV_SYN, true);
		this.#writer.write(new Uint8Array(bytes.buffer)).catch(() => {});
	}
}
