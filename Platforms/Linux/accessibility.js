import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {contains} from './motion.js';

export class Accessibility {
    constructor(path, onTyping) {
        this.path = path;
        this.onTyping = onTyping;
        this.watchTyping = false;
        this.retryAt = 0;
        this.invalidate();
    }

    invalidate() {
        this.generation = (this.generation ?? 0) + 1;
        this.target = null;
        this.windowId = null;
        this.lastQuery = -Infinity;
        this.lastRequest = null;
    }

    setTyping(enabled) {
        if (this.watchTyping === enabled)
            return;
        this.watchTyping = enabled;
        this.close();
        this.retryAt = 0;
    }

    close() {
        this.invalidate();
        if (this.pending?.timeout)
            GLib.source_remove(this.pending.timeout);
        this.pending = null;
        if (this.process) {
            this.process.force_exit();
            this.process = null;
        }
    }

    start(now) {
        if (this.process)
            return true;
        if (now < this.retryAt)
            return false;
        try {
            const command = ['gjs', '-m', this.path];
            if (this.watchTyping)
                command.push('--watch-typing');
            this.process = Gio.Subprocess.new(command,
                Gio.SubprocessFlags.STDIN_PIPE | Gio.SubprocessFlags.STDOUT_PIPE);
            const output = new Gio.DataInputStream({base_stream: this.process.get_stdout_pipe()});
            this.receive(this.process, output);
            return true;
        } catch {
            this.failed();
            return false;
        }
    }

    receive(process, output) {
        output.read_line_async(GLib.PRIORITY_DEFAULT, null, (stream, result) => {
            try {
                const [line] = stream.read_line_finish_utf8(result);
                if (this.process !== process)
                    return;
                if (line === null) {
                    this.failed();
                    return;
                }
                const response = JSON.parse(line);
                if (response.kind === 'typing') {
                    this.onTyping(response.pid, response.time);
                } else if (response.kind === 'target' && this.pending) {
                    const pending = this.pending;
                    GLib.source_remove(pending.timeout);
                    this.pending = null;
                    if (pending.generation === this.generation) {
                        this.target = response.rect ? {rect: response.rect, time: pending.time} : null;
                    }
                }
                this.receive(process, output);
            } catch {
                if (this.process === process)
                    this.failed();
            }
        });
    }

    query(request, now) {
        if (request.id !== this.windowId) {
            this.invalidate();
            this.windowId = request.id;
        }
        const moved = !this.lastRequest || Math.hypot(request.x - this.lastRequest.x, request.y - this.lastRequest.y) >= 2;
        if (!this.pending && now - this.lastQuery >= (moved ? 0.040 : 0.28) && this.start(now))
            this.send(request, now);
        return this.target && now - this.target.time < 0.75 &&
            contains(this.target.rect, request.x, request.y, 2) ? this.target.rect : null;
    }

    send(request, now) {
        this.lastQuery = now;
        this.lastRequest = request;
        const pending = {generation: this.generation, timeout: 0, time: now};
        this.pending = pending;
        pending.timeout = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 460, () => {
            pending.timeout = 0;
            this.failed();
            return GLib.SOURCE_REMOVE;
        });
        const bytes = new TextEncoder().encode(JSON.stringify(request) + '\n');
        this.process.get_stdin_pipe().write_all_async(bytes, GLib.PRIORITY_DEFAULT, null, (stream, result) => {
            try {
                stream.write_all_finish(result);
            } catch {
                if (this.pending === pending)
                    this.failed();
            }
        });
    }

    failed() {
        const windowId = this.windowId;
        this.close();
        this.windowId = windowId;
        this.retryAt = GLib.get_monotonic_time() / 1e6 + 1.5;
    }
}
