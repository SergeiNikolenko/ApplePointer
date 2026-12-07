import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {Accessibility} from './accessibility.js';
import {contains, Motion} from './motion.js';
import {Painter} from './painter.js';

const seconds = () => GLib.get_monotonic_time() / 1e6;
const rect = ({x, y, width, height}) => ({x, y, w: width, h: height});
const buttons = Clutter.ModifierType.BUTTON1_MASK | Clutter.ModifierType.BUTTON2_MASK |
    Clutter.ModifierType.BUTTON3_MASK;
const captureApps = /(?:snip|screenshot|spectacle|flameshot|obsproject|rustdesk|wayline|twindesk|remmina|sunshine|moonlight|anydesk|teamviewer)/i;

export default class ApplePointerExtension extends Extension {
    enable() {
        this.settings = this.getSettings();
        this.motion = new Motion();
        this.painter = new Painter();
        this.accessibility = new Accessibility(this.path + '/hit-test.js', (pid, time) => {
            if (this.config?.enabled && this.config.typing && pid === global.display.focus_window?.get_pid() &&
                time >= this.lastMove - 0.06)
                this.lastTyping = Math.max(this.lastTyping, time);
        });
        this.cursor = global.backend.get_cursor_tracker();
        this.seat = Clutter.get_default_backend().get_default_seat();
        this.windowTracker = Shell.WindowTracker.get_default();
        this.interfaceSettings = new Gio.Settings({schema_id: 'org.gnome.desktop.interface'});
        this.dark = this.interfaceSettings.get_string('color-scheme') === 'prefer-dark';
        this.lastSample = -Infinity;
        this.lastTyping = -Infinity;
        this.lastMove = seconds();
        this.painter.actor.connect('destroy', () => this.stopTimer());
        Main.layoutManager.addTopChrome(this.painter.actor);
        this.addPanel();
        this.settings.connectObject('changed', () => this.reload(), this);
        this.interfaceSettings.connectObject('changed::enable-animations', () => this.reload(), this);
        Main.sessionMode.connectObject('updated', () => this.suspend(), this);
        Main.layoutManager.connectObject('monitors-changed', () => this.suspend(), this);
        global.stage.connectObject('captured-event', (_stage, event) => this.onEvent(event), this);
        Main.wm.addKeybinding('toggle-shortcut', this.settings, Meta.KeyBindingFlags.NONE,
            Shell.ActionMode.NORMAL | Shell.ActionMode.OVERVIEW, () => this.toggle());
        this.reload();
        this.schedule(16);
    }

    disable() {
        this.stopTimer();
        this.suspend();
        Main.wm.removeKeybinding('toggle-shortcut');
        global.stage.disconnectObject(this);
        Main.layoutManager.disconnectObject(this);
        Main.sessionMode.disconnectObject(this);
        this.settings.disconnectObject(this);
        this.interfaceSettings.disconnectObject(this);
        this.accessibility.close();
        this.painter.actor.destroy();
        this.indicator.destroy();
        this.settings = null;
        this.accessibility = null;
        this.motion = null;
        this.indicator = null;
        this.enabledItem = null;
        this.windowTracker = null;
        this.painter = null;
        this.interfaceSettings = null;
        this.cursor = null;
        this.seat = null;
    }

    addPanel() {
        this.indicator = new PanelMenu.Button(0.5, 'ApplePointer', false);
        const icon = Gio.Icon.new_for_string(this.path + '/applepointer-symbolic.svg');
        this.indicator.add_child(new St.Icon({gicon: icon, style_class: 'system-status-icon'}));
        this.enabledItem = new PopupMenu.PopupSwitchMenuItem('ApplePointer', true);
        this.enabledItem.connect('toggled', (_item, state) => this.settings.set_boolean('enabled', state));
        this.indicator.menu.addMenuItem(this.enabledItem);
        const preferences = new PopupMenu.PopupMenuItem('Preferences');
        preferences.connect('activate', () => this.openPreferences());
        this.indicator.menu.addMenuItem(preferences);
        Main.panel.addToStatusArea(this.uuid, this.indicator);
    }

    toggle() {
        this.settings.set_boolean('enabled', !this.settings.get_boolean('enabled'));
    }

    reload() {
        const settings = this.settings;
        const style = settings.get_string('style');
        this.config = {
            enabled: settings.get_boolean('enabled'),
            style,
            material: settings.get_string('material'),
            size: settings.get_double(style === 'arrow' ? 'arrow-size' : 'dot-size'),
            contrast: settings.get_double('contrast'),
            specular: settings.get_boolean('specular'),
            dotOpacity: settings.get_double('dot-opacity'),
            highContrast: settings.get_boolean('high-contrast'),
            centerDot: settings.get_boolean('center-dot'),
            magnetism: settings.get_boolean('magnetism'),
            inertia: settings.get_boolean('inertia'),
            autohide: settings.get_boolean('autohide'),
            idle: settings.get_int('idle-seconds'),
            typing: settings.get_boolean('hide-while-typing'),
            shake: settings.get_boolean('shake-to-find'),
            reduced: !this.interfaceSettings.get_boolean('enable-animations'),
            exclusions: new Set(settings.get_string('excluded-apps').toLowerCase().split(/[\s,;]+/)),
        };
        this.enabledItem.setToggleState(this.config.enabled);
        this.suspend();
        this.accessibility.setTyping(this.config.enabled && this.config.typing);
        if ((!this.config.magnetism && !this.config.typing) || !this.config.enabled)
            this.accessibility.close();
        if (!this.config.typing)
            this.lastTyping = -Infinity;
    }

    onEvent(event) {
        const type = event.type();
        if (type === Clutter.EventType.KEY_PRESS && this.config?.typing) {
            const mods = event.get_state();
            const commands = Clutter.ModifierType.CONTROL_MASK | Clutter.ModifierType.ALT_MASK |
                Clutter.ModifierType.SUPER_MASK;
            const key = event.get_key_symbol();
            if (!(mods & commands) && ((key >= 0x20 && key < 0xff00) || key >= 0x01000000 ||
                key === Clutter.KEY_BackSpace || key === Clutter.KEY_Return))
                this.lastTyping = seconds();
        }
        if (type === Clutter.EventType.BUTTON_PRESS || type === Clutter.EventType.SCROLL) {
            this.lastMove = seconds();
            this.lastTyping = -Infinity;
            if (type === Clutter.EventType.SCROLL) {
                this.scrollUntil = this.lastMove + 0.15;
                this.accessibility.invalidate();
            }
        }
        return Clutter.EVENT_PROPAGATE;
    }

    releaseCursor() {
        if (this.inhibited) {
            this.cursor.uninhibit_cursor_visibility();
            this.seat.uninhibit_unfocus();
            this.inhibited = false;
        }
        this.painter.actor.hide();
    }

    suspend() {
        this.releaseCursor();
        this.previousTarget = null;
        if (this.motion.time !== null)
            this.accessibility.invalidate();
        this.motion.reset();
    }

    stopTimer() {
        if (this.timer)
            GLib.source_remove(this.timer);
        this.timer = 0;
    }

    schedule(delay) {
        this.timer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, delay, () => {
            this.timer = 0;
            try {
                this.schedule(this.tick());
            } catch (error) {
                this.suspend();
                console.error('ApplePointer paused: ' + error.stack);
                this.schedule(1000);
            }
            return GLib.SOURCE_REMOVE;
        });
    }

    windowAt(x, y) {
        const focus = global.display.focus_window;
        const windows = global.display.sort_windows_by_stacking(global.get_window_actors()
            .filter(actor => actor.visible)
            .map(actor => actor.meta_window)
            .filter(window => window?.showing_on_its_workspace()));
        return windows.reverse().find(window => contains(rect(window.get_frame_rect()), x, y)) ??
            (focus?.is_fullscreen() ? focus : null);
    }

    shellTarget(actor, monitor) {
        for (let node = actor; node && node !== global.stage; node = node.get_parent()) {
            if (!(node instanceof St.Button))
                continue;
            const [x, y] = node.get_transformed_position();
            const [w, h] = node.get_transformed_size();
            if (w < 8 || h < 8 || w > 420 || h > 150)
                continue;
            const style = node.get_style_class_name() ?? '';
            if (contains(monitor, x + w / 2, y + h / 2))
                return {x, y, w, h, kind: /app-well-app|show-apps|dash/.test(style) ? 'lift' : 'highlight'};
        }
        return null;
    }

    nativeCursor(target) {
        const texture = this.cursor.get_sprite();
        if (!texture)
            return true;
        const [x, y] = this.cursor.get_hot();
        const w = texture.get_width();
        const h = texture.get_height();
        if (w < 4 || h < 4 || x < 0 || y < 0)
            return true;
        const nearCorner = x / w < 0.28 && y / h < 0.28;
        const centered = x / w > 0.25 && x / w < 0.75 && y / h > 0.25 && y / h < 0.75;
        return !nearCorner && !(centered && target?.kind === 'beam') &&
            !(y / h < 0.36 && target?.kind === 'highlight');
    }

    sampleLuma(x, y, monitor, now) {
        if (this.sampling || now - this.lastSample < 0.16)
            return;
        const points = [[x - 10, y - 10], [x + 10, y - 10], [x - 10, y + 10]];
        const ink = this.painter.ink;
        if (ink)
            points.push([ink.x - 3, y], [ink.x + ink.w + 3, y], [x, ink.y - 3], [x, ink.y + ink.h + 3]);
        const point = points.find(([px, py]) => contains(monitor, px, py) &&
            (!this.painter.actor.visible || !contains(ink, px, py, 2)));
        if (!point)
            return;
        this.lastSample = now;
        this.sampling = new Shell.Screenshot();
        this.sampling.pick_color(...point.map(Math.floor), (source, result) => {
            this.sampling = null;
            try {
                const [ok, color] = source.pick_color_finish(result);
                if (!ok)
                    return;
                const luma = (color.red * 0.2126 + color.green * 0.7152 + color.blue * 0.0722) / 255;
                if (luma < 0.43 || luma > 0.57)
                    this.dark = luma < 0.43;
            } catch {
                this.lastSample = seconds() + 1;
            }
        });
    }

    tick() {
        const c = this.config;
        if (!c.enabled || Main.sessionMode.isLocked || Main.sessionMode.isGreeter ||
            Main.screenshotUI?.visible || Main.magnifier?.isActive() || Main.layoutManager._startingUp ||
            !Main.layoutManager.monitors.length) {
            this.suspend();
            return 100;
        }

        const [x, y, mods] = global.get_pointer();
        const monitor = Main.layoutManager.monitors.map(rect).find(area => contains(area, x, y));
        if (!monitor) {
            this.suspend();
            return 100;
        }

        const now = seconds();
        const input = this.motion.sample(now, x, y, c.inertia, c.shake);
        const pressed = Boolean(mods & buttons);
        if (input.moved || pressed)
            this.lastMove = now;
        if (pressed || input.moved && (input.distance >= 8 || now - this.lastTyping > 0.12))
            this.lastTyping = -Infinity;
        if (input.jump)
            this.accessibility.invalidate();

        if (!this.inhibited && !this.cursor.get_pointer_visible()) {
            this.suspend();
            return 50;
        }

        const actor = global.stage.get_actor_at_pos(Clutter.PickMode.REACTIVE, x, y);
        const shellTarget = c.magnetism ? this.shellTarget(actor, monitor) : null;
        const window = Main.overview.visible ? null : this.windowAt(x, y);
        const app = window ? this.windowTracker.get_window_app(window)?.get_id() ?? window.get_wm_class() ?? '' : '';
        if (!shellTarget && (window?.is_fullscreen() || (app && c.exclusions.has(app.toLowerCase())) ||
            captureApps.test(app))) {
            this.suspend();
            return 50;
        }

        if (c.typing)
            this.accessibility.start(now);

        let target = shellTarget;
        if (!target && c.magnetism && window && now >= (this.scrollUntil ?? 0) && !pressed && !input.fast) {
            target = this.accessibility.query({
                id: window.get_stable_sequence(),
                title: window.get_title() ?? '',
                pid: window.get_pid(),
                frame: rect(window.get_frame_rect()),
                buffer: rect(window.get_buffer_rect()),
                focused: window === global.display.focus_window,
                x, y,
            }, now);
        }
        if (pressed && this.previousTarget && contains(this.previousTarget, x, y, 4))
            target = this.previousTarget;
        if (input.fast)
            target = null;
        this.previousTarget = target;
        if (this.nativeCursor(target)) {
            this.releaseCursor();
            return 28;
        }

        const hidden = !pressed && (c.autohide && now - this.lastMove >= c.idle ||
            c.typing && this.lastTyping > -Infinity && now - this.lastTyping >= 0.06);
        this.sampleLuma(x, y, monitor, now);
        const state = this.motion.frame({target, pressed, hidden, size: c.size, style: c.style,
            dark: this.dark, reduced: c.reduced});
        this.painter.show(state, c, x, y, monitor);
        if (!this.inhibited) {
            this.seat.inhibit_unfocus();
            this.cursor.inhibit_cursor_visibility();
            this.inhibited = true;
        }
        return state.alpha <= 0.012 ? 50 : 16;
    }
}
