import Atspi from 'gi://Atspi';
import Gio from 'gi://Gio';
import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';

import {contains} from './motion.js';

const role = Atspi.Role;
const controls = new Set([
    role.PUSH_BUTTON, role.TOGGLE_BUTTON, role.CHECK_BOX, role.RADIO_BUTTON,
    role.MENU_ITEM, role.CHECK_MENU_ITEM, role.RADIO_MENU_ITEM, role.PAGE_TAB,
    role.COMBO_BOX, role.LIST_ITEM, role.TREE_ITEM, role.TABLE_ROW, role.LINK,
]);
const textRoles = new Set([role.TEXT, role.ENTRY, role.PASSWORD_TEXT, role.DOCUMENT_TEXT,
    role.DOCUMENT_WEB, role.PARAGRAPH, role.STATIC, role.LABEL, role.TERMINAL]);
const windowRoles = new Set([role.FRAME, role.WINDOW, role.DIALOG]);

function rectangle(value) {
    return value && {x: value.x, y: value.y, w: value.width, h: value.height};
}

function selectWindow(request) {
    const desktop = Atspi.get_desktop(0);
    for (let i = 0; i < desktop.get_child_count(); i++) {
        const app = desktop.get_child_at_index(i);
        if (!app || app.get_process_id() !== request.pid)
            continue;
        const matches = [];
        for (let j = 0; j < Math.min(app.get_child_count(), 60); j++) {
            const child = app.get_child_at_index(j);
            if (child && windowRoles.has(child.get_role()) &&
                child.get_state_set().contains(Atspi.StateType.SHOWING))
                matches.push(child);
        }
        return matches.find(child => child.get_name() === request.title) ??
            (matches.length === 1 ? matches[0] :
                request.focused ? matches.find(child => child.get_state_set().contains(Atspi.StateType.ACTIVE)) : null);
    }
    return null;
}

function originFor(window, request) {
    const component = window.get_component_iface();
    const local = rectangle(component?.get_extents(Atspi.CoordType.WINDOW));
    if (!local || local.w <= 0 || local.h <= 0)
        return null;
    const screen = rectangle(component.get_extents(Atspi.CoordType.SCREEN));
    const origins = [request.frame, request.buffer].filter(Boolean);
    const near = (a, b) => Math.abs(a.x - b.x) < 4 && Math.abs(a.y - b.y) < 4;
    if (screen && origins.some(origin => near(screen, origin)))
        return {x: screen.x - local.x, y: screen.y - local.y};
    const sizeError = origin => Math.abs(local.w - origin.w) + Math.abs(local.h - origin.h);
    origins.sort((a, b) => sizeError(a) - sizeError(b));
    return {x: origins[0].x - local.x, y: origins[0].y - local.y};
}

function textLine(component, x, y) {
    try {
        const text = component.get_text_iface();
        const offset = text?.get_offset_at_point(x, y, Atspi.CoordType.WINDOW) ?? -1;
        if (offset >= 0) {
            const line = rectangle(text.get_character_extents(offset, Atspi.CoordType.WINDOW));
            if (line && line.h >= 6 && line.h <= 100 && Math.abs(line.y + line.h / 2 - y) < line.h)
                return line;
        }
    } catch {
        return null;
    }
    return null;
}

function targetAt(node, x, y, maxWidth) {
    let beam = null;
    for (let current = node, i = 0; current && i < 8; current = current.get_parent(), i++) {
        const type = current.get_role();
        if (windowRoles.has(type))
            break;
        const state = current.get_state_set();
        if (!state.contains(Atspi.StateType.SHOWING))
            continue;
        const component = current.get_component_iface();
        if (!component)
            continue;
        const rect = rectangle(component.get_extents(Atspi.CoordType.WINDOW));
        if (!contains(rect, x, y))
            continue;
        const editable = state.contains(Atspi.StateType.EDITABLE);
        if (textRoles.has(type) || editable) {
            const line = textLine(current, x, y);
            if (line && !beam)
                beam = {x: rect.x, y: line.y, w: Math.min(rect.w, maxWidth), h: line.h, kind: 'beam'};
            if ((editable || type === role.ENTRY || type === role.PASSWORD_TEXT) && (beam || rect.h <= 100))
                return beam ?? {...rect, kind: 'beam'};
        }
        if (rect.w >= 8 && rect.h >= 8 && rect.w <= 420 && rect.h <= 150) {
            if (controls.has(type))
                return {...rect, kind: 'highlight'};
            if (type === role.SLIDER || type === role.SCROLL_BAR)
                return {...rect, kind: 'slider'};
        }
    }
    return beam;
}

function deepestAt(node, x, y, budget, deadline) {
    for (let depth = 0; depth < 12 && node && GLib.get_monotonic_time() < deadline; depth++) {
        const picked = node.get_component_iface()?.get_accessible_at_point(x, y, Atspi.CoordType.WINDOW);
        if (picked && picked !== node) {
            node = picked;
            continue;
        }
        let childAtPoint = null;
        const count = Math.min(node.get_child_count(), 80);
        for (let index = count - 1; index >= 0 && budget.left > 0 && GLib.get_monotonic_time() < deadline; index--) {
            budget.left--;
            const child = node.get_child_at_index(index);
            if (!child || !child.get_state_set().contains(Atspi.StateType.SHOWING))
                continue;
            const rect = rectangle(child.get_component_iface()?.get_extents(Atspi.CoordType.WINDOW));
            if (contains(rect, x, y)) {
                childAtPoint = child;
                break;
            }
        }
        if (!childAtPoint)
            break;
        node = childAtPoint;
    }
    return node;
}

function lookup(request) {
    const window = selectWindow(request);
    if (!window)
        return null;
    const origin = originFor(window, request);
    if (!origin)
        return null;
    const x = Math.trunc(request.x - origin.x);
    const y = Math.trunc(request.y - origin.y);
    const node = deepestAt(window, x, y, {left: 65}, GLib.get_monotonic_time() + 90000);
    const target = targetAt(node, x, y, request.frame.w);
    if (!target)
        return null;
    return {...target, x: target.x + origin.x, y: target.y + origin.y};
}

Atspi.init();
Atspi.set_timeout(120, 150);
const loop = new GLib.MainLoop(null, false);
const input = new Gio.DataInputStream({base_stream: new GioUnix.InputStream({fd: 0})});
let listener = null;
if (ARGV.includes('--watch-typing')) {
    listener = Atspi.EventListener.new(event => {
        try {
            const time = GLib.get_monotonic_time() / 1e6;
            const source = event.source;
            const state = source.get_state_set();
            if (state.contains(Atspi.StateType.FOCUSED) && state.contains(Atspi.StateType.EDITABLE))
                print(JSON.stringify({kind: 'typing', pid: source.get_process_id(), time}));
        } catch {
            return;
        }
    });
    listener.register('object:text-changed');
}

function read() {
    input.read_line_async(GLib.PRIORITY_DEFAULT, null, (stream, result) => {
        const [line] = stream.read_line_finish_utf8(result);
        if (line === null) {
            loop.quit();
            return;
        }
        let rect = null;
        try {
            rect = lookup(JSON.parse(line));
        } catch {
            rect = null;
        }
        print(JSON.stringify({kind: 'target', rect}));
        read();
    });
}

read();
loop.run();
listener?.deregister('object:text-changed');
Atspi.exit();
