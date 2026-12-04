import Adw from 'gi://Adw';
import Gio from 'gi://Gio';
import Gtk from 'gi://Gtk';
import {ExtensionPreferences} from 'resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js';

export default class ApplePointerPreferences extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const settings = this.getSettings();
        const page = new Adw.PreferencesPage();
        const pointer = new Adw.PreferencesGroup({title: 'Pointer'});
        const behavior = new Adw.PreferencesGroup({title: 'Behavior'});
        const apps = new Adw.PreferencesGroup({title: 'Apps'});
        page.add(pointer);
        page.add(behavior);
        page.add(apps);
        window.add(page);

        const toggle = (group, key, title) => {
            const row = new Adw.SwitchRow({title});
            settings.bind(key, row, 'active', Gio.SettingsBindFlags.DEFAULT);
            group.add(row);
        };
        const choice = (group, key, title, values, labels) => {
            const row = new Adw.ComboRow({
                title,
                model: Gtk.StringList.new(labels),
                selected: values.indexOf(settings.get_string(key)),
            });
            row.connect('notify::selected', () => settings.set_string(key, values[row.selected]));
            group.add(row);
        };
        const number = (group, key, title, min, max, step, digits) => {
            const row = Adw.SpinRow.new_with_range(min, max, step);
            row.title = title;
            row.digits = digits;
            settings.bind(key, row, 'value', Gio.SettingsBindFlags.DEFAULT);
            group.add(row);
        };

        toggle(pointer, 'enabled', 'ApplePointer');
        choice(pointer, 'style', 'Style', ['arrow', 'dot'], ['Arrow', 'Dot']);
        choice(pointer, 'material', 'Material', ['glass', 'classic'], ['Glass', 'Classic']);
        number(pointer, 'arrow-size', 'Arrow size', 1, 2, 0.1, 1);
        number(pointer, 'dot-size', 'Dot size', 0.5, 2, 0.1, 1);
        number(pointer, 'dot-opacity', 'Dot opacity', 0.5, 1.5, 0.1, 1);
        number(pointer, 'contrast', 'Highlight contrast', 0.5, 2, 0.1, 1);
        toggle(pointer, 'specular', 'Specular highlight');
        toggle(pointer, 'high-contrast', 'Increase contrast');
        toggle(pointer, 'center-dot', 'Center dot');
        toggle(behavior, 'magnetism', 'Magnetic snap');
        toggle(behavior, 'inertia', 'Fast-flight inertia');
        toggle(behavior, 'autohide', 'Auto-hide when idle');
        number(behavior, 'idle-seconds', 'Idle time (seconds)', 1, 15, 1, 0);
        toggle(behavior, 'hide-while-typing', 'Hide while typing');
        toggle(behavior, 'shake-to-find', 'Shake to find');

        const exclusions = new Adw.EntryRow({title: 'Excluded application IDs'});
        exclusions.tooltip_text = 'Enter desktop application IDs separated by commas.';
        settings.bind('excluded-apps', exclusions, 'text', Gio.SettingsBindFlags.DEFAULT);
        apps.add(exclusions);
    }
}
