import Cairo from 'cairo';
import St from 'gi://St';

function rounded(cr, x, y, w, h, radius) {
    const r = Math.min(w / 2, h / 2, Math.max(radius, 0.1));
    cr.newSubPath();
    cr.arc(x + w - r, y + r, r, -Math.PI / 2, 0);
    cr.arc(x + w - r, y + h - r, r, 0, Math.PI / 2);
    cr.arc(x + r, y + h - r, r, Math.PI / 2, Math.PI);
    cr.arc(x + r, y + r, r, Math.PI, Math.PI * 1.5);
    cr.closePath();
}

function arrow(cr, x, y, scaleX, scaleY) {
    cr.save();
    cr.translate(x, y);
    cr.scale(scaleX, scaleY);
    cr.moveTo(0, 0);
    cr.curveTo(0, -0.5, 0.6, -0.7, 1, -0.3);
    cr.lineTo(15, 12.4);
    cr.curveTo(15.6, 13, 15.2, 13.8, 14.4, 13.8);
    cr.lineTo(8.6, 13.8);
    cr.lineTo(5.2, 19.2);
    cr.curveTo(4.8, 19.8, 3.9, 19.6, 3.7, 18.8);
    cr.closePath();
    cr.restore();
}

export class Painter {
    constructor() {
        this.actor = new St.DrawingArea({reactive: false, visible: false, name: 'applepointer-overlay'});
        this.actor.connect('repaint', actor => this.paint(actor.get_context()));
    }

    show(state, config, rawX, rawY, monitor) {
        const pad = 4 + (state.arrow ? 21 * config.size * state.scale : 0);
        const left = Math.floor(state.x - state.w / 2 - pad);
        const top = Math.floor(state.y - state.h / 2 - pad);
        const width = Math.ceil(state.x + state.w / 2 + pad) - left;
        const height = Math.ceil(state.y + state.h / 2 + pad) - top;
        const halfWidth = state.arrow && state.morph < 0.015 ? 0 : state.w / 2;
        const halfHeight = state.arrow && state.morph < 0.015 ? 0 : state.h / 2;
        const arrowSize = state.arrow && state.morph < 0.985 ? config.size * state.scale : 0;
        const flipX = state.x + 16 * arrowSize >= monitor.x + monitor.w ? -1 : 1;
        const flipY = state.y + 20 * arrowSize >= monitor.y + monitor.h ? -1 : 1;
        const inkLeft = state.x - Math.max(halfWidth, flipX < 0 ? 16 * arrowSize : 0);
        const inkRight = state.x + Math.max(halfWidth, flipX > 0 ? 16 * arrowSize : 0);
        const inkTop = state.y - Math.max(halfHeight, flipY < 0 ? 20 * arrowSize : 0);
        const inkBottom = state.y + Math.max(halfHeight, flipY > 0 ? 20 * arrowSize : 0);
        this.ink = {x: inkLeft, y: inkTop, w: inkRight - inkLeft, h: inkBottom - inkTop};
        this.frame = {...state, x: state.x - left, y: state.y - top,
            rawX: rawX - left, rawY: rawY - top, flipX, flipY};
        this.config = config;
        this.actor.set_position(left, top);
        this.actor.set_size(width, height);
        if (state.alpha > 0.012) {
            const parent = this.actor.get_parent();
            if (parent && parent.get_last_child() !== this.actor)
                parent.set_child_above_sibling(this.actor, null);
            this.actor.show();
            this.actor.queue_repaint();
        } else {
            this.actor.hide();
        }
    }

    paint(cr) {
        try {
            if (!this.frame)
                return;
            const s = this.frame;
            const c = this.config;
            const glass = c.material === 'glass';
            const tint = c.highContrast ? (s.dark < 0.5 ? 0 : 1) : 0.08 + 0.87 * s.dark;
            const edge = 1 - tint;
            const shapeAlpha = s.alpha * (s.arrow ? s.morph : 1);
            const arrowAlpha = s.alpha * (1 - s.morph);
            cr.setLineJoin(Cairo.LineJoin.ROUND);
            if (shapeAlpha > 0.003) {
                rounded(cr, s.x - s.w / 2, s.y - s.h / 2, s.w, s.h, s.radius);
                let fill = s.beam ? 0.90 : s.morph > 0.5 ? (glass ? 0.25 : 0.33) : (glass ? 0.66 : 0.78);
                if (!s.arrow && s.morph < 0.5)
                    fill *= c.dotOpacity;
                cr.setSourceRGBA(tint, tint, tint,
                    Math.min(1, fill * c.contrast * (c.highContrast ? 1.35 : 1)) * shapeAlpha);
                cr.fillPreserve();
                if (glass && c.specular && !s.beam) {
                    const glow = new Cairo.RadialGradient(s.rawX, s.rawY - s.h * 0.3, 0,
                        s.rawX, s.rawY - s.h * 0.3, Math.max(6, Math.min(s.w, s.h) * 0.95));
                    glow.addColorStopRGBA(0, 1, 1, 1, shapeAlpha * 0.30);
                    glow.addColorStopRGBA(1, 1, 1, 1, 0);
                    cr.setSource(glow);
                    cr.fillPreserve();
                }
                cr.setSourceRGBA(edge, edge, edge, shapeAlpha * (c.highContrast ? 1 : s.morph > 0.5 ? 0.42 : 0.86));
                cr.setLineWidth(s.lift ? 1.6 : 1);
                cr.stroke();
                if (c.centerDot && !s.arrow && s.morph < 0.75) {
                    cr.arc(s.x, s.y, 1.5 * c.size, 0, 2 * Math.PI);
                    cr.setSourceRGBA(edge, edge, edge, shapeAlpha * (1 - s.morph));
                    cr.fill();
                }
                if (s.slider && s.morph > 0.5)
                    this.chevrons(cr, s, tint, shapeAlpha);
            }
            if (s.arrow && arrowAlpha > 0.003) {
                arrow(cr, s.x, s.y, c.size * s.scale * s.flipX, c.size * s.scale * s.flipY);
                cr.setSourceRGBA(tint, tint, tint, arrowAlpha * 0.95);
                cr.fillPreserve();
                cr.setSourceRGBA(edge, edge, edge, arrowAlpha * 0.94);
                cr.setLineWidth(1.35);
                cr.stroke();
            }
        } finally {
            cr.$dispose();
        }
    }

    chevrons(cr, s, tint, alpha) {
        const vertical = s.h > s.w;
        cr.save();
        cr.translate(s.x, s.y);
        if (vertical)
            cr.rotate(Math.PI / 2);
        const half = (vertical ? s.h : s.w) / 2;
        for (const side of [-1, 1]) {
            cr.moveTo(side * (half - 9), -3);
            cr.lineTo(side * (half - 5), 0);
            cr.lineTo(side * (half - 9), 3);
        }
        cr.setSourceRGBA(tint, tint, tint, alpha * 0.9);
        cr.setLineWidth(1.4);
        cr.stroke();
        cr.restore();
    }
}
