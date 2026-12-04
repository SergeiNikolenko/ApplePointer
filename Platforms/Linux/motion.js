const clamp = (value, limit) => Math.max(-limit, Math.min(limit, value));

class Spring {
    constructor(value) {
        this.reset(value);
    }

    reset(value) {
        this.value = value;
        this.velocity = 0;
    }

    step(goal, elapsed, response) {
        const omega = 2 * Math.PI / response;
        const decay = Math.exp(-omega * elapsed);
        const offset = this.value - goal;
        const b = this.velocity + omega * offset;
        this.value = goal + decay * (offset + b * elapsed);
        this.velocity = decay * (this.velocity - omega * b * elapsed);
        return this.value;
    }
}

export function contains(rect, x, y, padding = 0) {
    return rect && x >= rect.x - padding && x < rect.x + rect.w + padding &&
        y >= rect.y - padding && y < rect.y + rect.h + padding;
}

export class Motion {
    constructor() {
        this.x = new Spring(0);
        this.y = new Spring(0);
        this.width = new Spring(19);
        this.height = new Spring(19);
        this.radius = new Spring(9.5);
        this.shape = new Spring(0);
        this.press = new Spring(1);
        this.alpha = new Spring(1);
        this.luma = new Spring(0);
        this.find = new Spring(1);
        this.reset();
    }

    reset() {
        this.time = null;
        this.speed = 0;
        this.reversals = 0;
        this.direction = 0;
        this.lastReversal = -Infinity;
        this.findUntil = -Infinity;
    }

    sample(now, x, y, inertia, shake) {
        const dx = this.time === null ? 0 : x - this.rawX;
        const dy = this.time === null ? 0 : y - this.rawY;
        const distance = Math.hypot(dx, dy);
        const jump = distance > 240 || this.time === null || now - this.time > 0.25;
        this.elapsed = jump ? 0.016 : Math.max(0.001, Math.min(0.05, now - this.time));
        this.speed = jump ? 0 : this.speed * 0.75 + 0.25 * distance / this.elapsed;
        if (jump) {
            this.x.reset(x);
            this.y.reset(y);
            this.shape.reset(0);
            this.alpha.reset(1);
            this.reversals = 0;
            this.direction = 0;
            this.findUntil = -Infinity;
            this.find.reset(1);
        } else if (shake && Math.abs(dx) > 6 && Math.abs(dx) > Math.abs(dy) * 1.5) {
            const direction = Math.sign(dx);
            if (this.direction && this.direction !== direction) {
                this.reversals = now - this.lastReversal < 0.14 ? this.reversals + 1 : 1;
                this.lastReversal = now;
                if (this.reversals >= 6)
                    this.findUntil = now + 0.55;
            }
            this.direction = direction;
        }
        this.rawX = x;
        this.rawY = y;
        this.time = now;
        return {moved: jump || distance > 0, fast: inertia && this.speed > 1000, jump, distance};
    }

    frame({target, pressed, hidden, size, style, dark, reduced}) {
        const x = this.rawX;
        const y = this.rawY;
        const finding = this.time < this.findUntil;
        if (finding)
            target = null;
        const beam = target?.kind === 'beam';
        const lift = target?.kind === 'lift';
        const dot = 19 * size;
        let width = dot;
        let height = dot;
        let radius = dot / 2;
        let goalX = x;
        let goalY = y;
        if (target) {
            const centerX = target.x + target.w / 2;
            const centerY = target.y + target.h / 2;
            const slip = lift ? 0.055 : 0.09;
            width = beam ? 3 * size : target.w + (lift ? 8 : 6);
            height = beam ? Math.max(24, Math.min(target.h, 100)) : target.h + (lift ? 8 : 4);
            radius = beam ? width / 2 : target.kind === 'slider' ? height / 2 : Math.min(height / 2, width / 2, 12);
            goalX = beam ? x : centerX + clamp((x - centerX) * slip, 12);
            goalY = beam ? centerY : centerY + clamp((y - centerY) * slip, 10);
        }
        const step = (spring, goal, response) => {
            if (reduced)
                spring.reset(goal);
            return spring.step(goal, this.elapsed, response);
        };
        const scale = step(this.press, pressed ? 0.9 : 1, 0.11) *
            step(this.find, finding ? 2.4 : 1, 0.2);
        return {
            x: step(this.x, goalX, target ? 0.14 : 0.017),
            y: step(this.y, goalY, target ? 0.14 : 0.017),
            w: step(this.width, width, 0.175) * scale,
            h: step(this.height, height, 0.175) * scale,
            radius: step(this.radius, radius, 0.175) * scale,
            morph: step(this.shape, target ? 1 : 0, 0.175),
            alpha: step(this.alpha, hidden ? 0 : 1, hidden ? 0.32 : 0.16),
            dark: step(this.luma, dark ? 1 : 0, 0.3),
            arrow: style === 'arrow',
            scale,
            beam,
            lift,
            slider: target?.kind === 'slider',
        };
    }
}
