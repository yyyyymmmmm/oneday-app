// MARK: - 紫晶 3D 安全锁（3D Lavender Padlock Unlock）
//
// 参考实现：https://stringers.io/motion/code/swiftui/3d-lavender-padlock-unlock.swift
// 效果实录逐帧核对：紫晶锁体、锁梁弹开、星芒、紫→白渐变（420×914，5.34s）。
// 弹簧、时序与缓动参数完整保留原值，仅做命名空间化（Clock/Motion 等通用名
// 会撞项目符号）与一键开锁（one-shot）接入；不引入参考以外的新依赖。
// 锁屏配色跟深浅模式变（2026-12-06 先生裁）：浅色走自家晨蓝 #4699FE、
// 与 Ivory Tide 象牙纸面协调；深色走亮紫晶（深底亮色光晕）。颜色只参数化，
// 时序/弹簧/缓动一律不动；mode 经 uniform u.c.z 传入（0 浅色 / 1 深色）。
//
// 关键时序（5.5s 循环）：
//   0.95  anticipation rattle   1.30 锁梁弹开（欠阻尼弹簧）
//   4.00 锁梁扣回               4.17 撞击回稳
// 开锁弹簧：open = 1 - exp(-6.2u) * cos(15.5u)；拖拽回位弹簧 k=95, d=8.5；
// 点按旋转 1.1s、缓动 (1-(1-k)^3.2)；MTKView 60fps。

import MetalKit
import OneDayDesign
import QuartzCore
import SwiftUI

// MARK: - Shared clock / motion choreography

enum PadlockClock {
    static let t0 = CACurrentMediaTime()
    static var now: Double { CACurrentMediaTime() - t0 }
    static let period: Double = 5.5
}

struct PadlockPose {
    var yaw: Float = 0, pitch: Float = 0, roll: Float = 0
    var open: Float = 0, y: Float = 0, scale: Float = 1, squash: Float = 1
    var glint: Float = -3
}

/// Timeline (seconds inside the 5.5 s loop)
/// 0.95  anticipation rattle   1.30 shackle pops (spring)   4.00 shackle snaps shut   4.18 impact settle
enum PadlockMotion {
    static let tRattle = 0.95, tOpen = 1.30, tClose = 4.00, tImpact = 4.17

    /// 一键开锁版：tau 为开锁成功后的绝对秒数（不取余）；调用方在 2.6s 处
    /// 截断——此时开锁弹簧已收敛（open≈1），且未到 4.00 的扣回点，锁梁保持弹开。
    static func poseAtTau(_ tau: Double) -> PadlockPose {
        let P = PadlockClock.period
        let ph = tau / P * 2 * .pi
        var p = PadlockPose()

        // slow periodic showcase sway
        var yaw = -0.40 * cos(ph) + 0.10 * sin(2 * ph)
        var pitch = 0.16 + 0.08 * sin(ph + 0.6)
        var roll = 0.035 * sin(ph * 2 + 1.0)
        var y = 0.035 * sin(ph * 2)
        var scale = 1.0
        var squash = 1.0

        // anticipation rattle + shackle press
        let a = tau - tRattle
        var press = 0.0
        if a > 0 && a < 0.35 {
            let env = sin(.pi * a / 0.35)
            roll += sin(a * 52) * 0.05 * env
            press = -0.10 * env * env
            squash -= 0.035 * env
        }

        // unlock: under-damped spring
        let u = tau - tOpen
        var open = 0.0
        if u > 0 {
            open = 1 - exp(-6.2 * u) * cos(15.5 * u)
            yaw += 0.34 * exp(-3.2 * u) * sin(7.5 * u)
            y += 0.085 * exp(-4.5 * u) * sin(11 * u)
            squash += 0.06 * exp(-6 * u) * sin(15 * u)
            roll += -0.07 * exp(-4 * u) * sin(9 * u)
            scale += 0.07 * exp(-5 * u) * sin(8 * u)
        }

        // snap shut (ease-in, accelerating)
        let c = tau - tClose
        if c > 0 {
            let k = min(c / 0.17, 1)
            open *= 1 - k * k * k
        }
        // impact
        let m = tau - tImpact
        if m > 0 {
            y -= 0.10 * exp(-6.5 * m) * sin(14 * m)
            squash -= 0.085 * exp(-7.5 * m) * sin(17 * m)
            pitch += 0.22 * exp(-4.2 * m) * sin(6.5 * m)
            roll += 0.05 * exp(-5 * m) * sin(12 * m)
            scale -= 0.07 * exp(-4.5 * m) * sin(7 * m)
        }

        p.yaw = Float(yaw); p.pitch = Float(pitch); p.roll = Float(roll)
        p.open = Float(open + press); p.y = Float(y); p.scale = Float(scale); p.squash = Float(squash)
        // light sweep just after unlock
        p.glint = u > 0 ? Float(-1.6 + u * 3.4) : -3
        return p
    }
}

// MARK: - Interaction state

final class PadlockInteraction {
    nonisolated(unsafe) static let shared = PadlockInteraction()
    var dragging = false
    var yaw: Double = 0, pitch: Double = 0
    var vYaw: Double = 0, vPitch: Double = 0
    var baseYaw: Double = 0, basePitch: Double = 0
    var taps: [Double] = []
    private var last = PadlockClock.now

    func tap() {
        let n = PadlockClock.now
        taps.append(n)
        if taps.count > 6 { taps.removeFirst(taps.count - 6) }
    }

    /// spring the drag offset back home when released
    func step() {
        let n = PadlockClock.now
        let dt = min(n - last, 1.0 / 30.0)
        last = n
        guard !dragging else { return }
        let k = 95.0, d = 8.5
        vYaw += (-k * yaw - d * vYaw) * dt; yaw += vYaw * dt
        vPitch += (-k * pitch - d * vPitch) * dt; pitch += vPitch * dt
    }

    /// extra tap flourish: one full spin + pop
    func tapSpin(_ now: Double) -> (yaw: Double, pop: Double) {
        var yawAdd = 0.0, pop = 0.0
        for t in taps {
            let x = now - t
            if x >= 0 && x < 1.1 {
                let k = min(x / 0.95, 1)
                yawAdd += 2 * .pi * (1 - pow(1 - k, 3.2))
                pop += 0.10 * exp(-5 * x) * sin(13 * x)
            }
        }
        return (yawAdd, pop)
    }
}

// MARK: - Unlock driver（闭锁待机 / 验证开锁两种走法）

/// 锁屏每帧的姿态来源。待机时保持闭合；面容通过后切 one-shot，
/// 锁梁在 1.30s 弹开、2.6s 处截断保持弹开，门面随后淡出。
/// 普通 final class＋NSLock：MTKView 的 draw 是非隔离上下文，
/// @MainActor 隔离的 pose 在此调会编译报错；门面不观察它，锁就够了。
final class PadlockUnlockDriver {
    enum Mode { case locked; case unlock(startedAt: Double) }
    private let lock = NSLock()
    private var _mode: Mode = .locked

    var mode: Mode {
        get { lock.withLock { _mode } }
        set { lock.withLock { _mode = newValue } }
    }

    func beginUnlock() { mode = .unlock(startedAt: PadlockClock.now) }

    func reset() { mode = .locked }

    func pose(now: Double) -> PadlockPose {
        switch mode {
        case .locked:
            return PadlockMotion.poseAtTau(0)
        case .unlock(let start):
            let tau = now - start
            return PadlockMotion.poseAtTau(min(max(tau, 0), 2.6))
        }
    }
}

// MARK: - Metal ray-marched padlock

let padlockShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut vmain(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = p * 2.0 - 1.0;
    return o;
}

struct U { float4 a; float4 b; float4 c; };
struct Par { float yaw; float pitch; float roll; float open; float y; float scale; float squash; };

static float2 rot(float2 p, float a) { float c = cos(a), s = sin(a); return float2(c*p.x - s*p.y, s*p.x + c*p.y); }
static float smin(float a, float b, float k) { float h = saturate(0.5 + 0.5*(b-a)/k); return mix(b, a, h) - k*h*(1.0-h); }
static float smax(float a, float b, float k) { return -smin(-a, -b, k); }
static float sdRoundBox(float3 p, float3 b, float r) {
    float3 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}
static float sdRR2(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
static float keyhole(float2 p) {
    float c = length(p - float2(0.0, 0.075)) - 0.098;
    float h = saturate((0.06 - p.y) / 0.24);
    float s = max(abs(p.x) - mix(0.036, 0.074, h), abs(p.y + 0.06) - 0.12) - 0.012;
    return min(c, s);
}

constant float SR = 0.335;   // shackle arc radius
constant float ST = 0.098;   // shackle tube radius

static float3 toModel(float3 p, Par q) {
    p.y -= q.y;
    p /= q.scale;
    p.xy = rot(p.xy, -q.roll);
    p.yz = rot(p.yz, -q.pitch);
    p.xz = rot(p.xz, -q.yaw);
    float sx = 1.0 / sqrt(q.squash);
    p.y += 0.9;                        // squash is anchored near the lock's base
    p /= float3(sx, q.squash, sx);
    p.y -= 0.9;
    p.y -= 0.11;
    return p;
}

// x: distance, y: material (0 body, 1 shackle)
static float2 mapM(float3 p, Par q) {
    float3 pb = p - float3(0.0, -0.38, 0.0);
    float db = sdRoundBox(pb, float3(0.60, 0.50, 0.27), 0.17);
    float d2 = sdRR2(pb.xy, float2(0.455, 0.355), 0.13);
    float az = abs(pb.z) - 0.27;
    db = smax(db, -max(d2, abs(az) - 0.032), 0.03);
    db = smax(db, -max(keyhole(pb.xy), abs(az) - 0.11), 0.014);

    float3 pc = float3(abs(p.x) - SR, p.y - 0.125, p.z);
    float dc = max(length(pc.xz) - 0.148, abs(pc.y) - 0.028) - 0.014;
    db = smin(db, dc, 0.03);

    float o = q.open;
    float3 ps = p - float3(-SR, 0.215 + 0.25 * o, 0.0);
    ps.xz = rot(ps.xz, 0.95 * max(o, 0.0));
    ps.x -= SR;
    float ds;
    if (ps.y > 0.0) {
        ds = length(float2(length(ps.xy) - SR, ps.z)) - ST;
    } else {
        float L = ps.x < 0.0 ? 0.52 : 0.17;
        float3 e = float3(abs(ps.x) - SR, ps.y - clamp(ps.y, -L, 0.0), ps.z);
        ds = length(e) - ST;
    }
    return db < ds ? float2(db, 0.0) : float2(ds, 1.0);
}

static float2 map(float3 p, Par q) {
    float3 m = toModel(p, q);
    float2 r = mapM(m, q);
    r.x *= q.scale * min(q.squash, 1.0 / sqrt(q.squash)) * 0.92;
    return r;
}

static float3 calcN(float3 p, Par q) {
    const float2 e = float2(1.0, -1.0) * 0.0018;
    return normalize(e.xyy * map(p + e.xyy, q).x + e.yyx * map(p + e.yyx, q).x +
                     e.yxy * map(p + e.yxy, q).x + e.xxx * map(p + e.xxx, q).x);
}

static float3 envMap(float3 r, float mode) {
    float3 lo = mix(float3(0.27, 0.60, 1.00), float3(0.50, 0.36, 1.00), mode);
    float3 mid = mix(float3(0.78, 0.87, 1.00), float3(0.82, 0.76, 1.00), mode);
    float3 hi = float3(1.0, 0.99, 1.0);
    float3 c = mix(lo, mid, smoothstep(-0.7, 0.15, r.y));
    c = mix(c, hi, smoothstep(0.1, 0.85, r.y));
    // soft-box strips
    float sb = smoothstep(0.50, 0.62, r.y) * smoothstep(0.55, 0.15, abs(r.x + 0.25));
    c += sb * 0.55;
    float side = smoothstep(0.72, 0.9, r.x) * smoothstep(0.7, 0.1, abs(r.y - 0.1));
    c += side * mix(float3(0.55, 0.75, 1.00), float3(1.0, 0.82, 0.96), mode) * 0.35;
    return c;
}

fragment float4 fmain(VOut in [[stage_in]], constant U &u [[buffer(0)]]) {
    float2 res = u.a.xy;
    Par q;
    q.yaw = u.a.z; q.pitch = u.a.w;
    q.roll = u.b.x; q.open = u.b.y; q.y = u.b.z; q.scale = u.b.w;
    q.squash = u.c.x;
    float glint = u.c.y;
    float mode = u.c.z;  // 0 浅色（晨蓝）/ 1 深色（亮紫晶），Swift 侧随 colorScheme 写

    float2 uv = in.uv;                       // square view: -1..1
    const float K = 0.2;
    float3 ro = float3(0.0, 0.0, 7.0);
    float3 rd = normalize(float3(uv * K, -1.0));
    float pix = 2.0 * K / res.y;

    // contact shadow on the invisible floor
    float sw = 0.40 + 0.12 * abs(cos(q.yaw));
    float lift = clamp(q.y * 3.0, -0.5, 0.6);
    float2 sp = float2(uv.x * 1.4 / (sw * (1.0 + 0.35 * lift)), (uv.y * 1.4 + 1.20) / 0.085);
    float sa = 0.30 * exp(-dot(sp, sp)) * (1.0 - 0.45 * lift);
    float3 sc = mix(float3(0.20, 0.35, 0.75), float3(0.33, 0.22, 0.74), mode);

    float3 col = float3(0.0);
    float alpha = 0.0;

    // bounding sphere
    float3 bc = float3(0.0, q.y, 0.0);
    float bR = 1.28 * q.scale;
    float3 oc = ro - bc;
    float bb = dot(oc, rd);
    float disc = bb * bb - (dot(oc, oc) - bR * bR);
    if (disc > 0.0) {
        float sq = sqrt(disc);
        float t = -bb - sq;
        float tEnd = -bb + sq;
        float mn = 1e9, tMn = t;
        bool hit = false;
        for (int i = 0; i < 72; i++) {
            float d = map(ro + rd * t, q).x;
            float r = d / t;
            if (r < mn) { mn = r; tMn = t; }
            if (d < 0.0006 * t) { hit = true; break; }
            t += d;
            if (t > tEnd) break;
        }
        float cov = hit ? 1.0 : 1.0 - smoothstep(0.0, 1.6 * pix, mn);
        if (cov > 0.003) {
            float tt = hit ? t : tMn;
            float3 p = ro + rd * tt;
            float3 n = calcN(p, q);
            float3 v = -rd;
            float mat = map(p, q).y;
            float3 pm = toModel(p, q);
            float3 pb = pm - float3(0.0, -0.38, 0.0);

            // materials
            float3 base = mix(float3(0.27, 0.60, 1.00), float3(0.60, 0.47, 1.00), mode);
            float gloss = 1.0;
            if (mat > 0.5) {
                base = mix(float3(0.42, 0.68, 1.00), float3(0.72, 0.62, 1.00), mode);
                gloss = 1.4;
            } else {
                float d2 = sdRR2(pb.xy, float2(0.455, 0.355), 0.13);
                float front = smoothstep(0.20, 0.232, abs(pb.z));
                float plate = smoothstep(0.012, -0.012, d2) * front;
                base = mix(base, mix(float3(0.55, 0.72, 1.00), float3(0.74, 0.64, 1.00), mode), plate);
                // soft vertical tint on the face plate
                base *= mix(1.0, 0.90 + 0.16 * smoothstep(-0.4, 0.4, pb.y), plate);
                float kh = keyhole(pb.xy);
                float inKey = smoothstep(0.012, -0.006, kh) * smoothstep(0.236, 0.228, abs(pb.z));
                float khRim = smoothstep(0.03, 0.0, abs(kh - 0.012)) * front;
                base = mix(base, mix(float3(0.72, 0.82, 1.00), float3(0.80, 0.74, 1.00), mode), khRim * 0.35 * (1.0 - inKey));
                base = mix(base, mix(float3(0.10, 0.25, 0.55), float3(0.185, 0.105, 0.47), mode), inKey);
                gloss = mix(gloss, 0.25, inKey);
            }

            float3 l = normalize(float3(-0.48, 0.78, 0.55));
            float ndl = dot(n, l);

            // soft shadow
            float sh = 1.0;
            float ts = 0.03;
            for (int i = 0; i < 14; i++) {
                float h = map(p + n * 0.012 + l * ts, q).x;
                sh = min(sh, 9.0 * h / ts);
                ts += clamp(h, 0.03, 0.22);
                if (sh < 0.02 || ts > 1.6) break;
            }
            sh = saturate(sh);
            sh = sh * sh * (3.0 - 2.0 * sh);

            // ambient occlusion
            float ao = 0.0, sca = 1.0;
            for (int i = 1; i <= 4; i++) {
                float h = 0.035 * float(i);
                ao += (h - map(p + n * h, q).x) * sca;
                sca *= 0.72;
            }
            ao = saturate(1.0 - 2.6 * ao);

            float wrap = saturate(ndl * 0.5 + 0.5);
            float diff = saturate(ndl) * sh;
            float3 amb = mix(mix(float3(0.42, 0.58, 1.00), float3(0.50, 0.36, 0.95), mode), float3(1.0, 0.97, 1.0), saturate(n.y * 0.5 + 0.5));
            float3 c = base * (0.40 * amb + 0.30 * wrap * wrap + 0.52 * diff) * mix(0.62, 1.0, ao);
            c *= 1.30;

            // subsurface-ish violet/pink bounce
            c += mix(float3(0.55, 0.75, 1.00), float3(1.0, 0.62, 0.95), mode) * pow(saturate(dot(n, normalize(float3(0.7, -0.35, 0.35)))), 2.0) * 0.10 * ao;

            float3 hv = normalize(l + v);
            float ndh = saturate(dot(n, hv));
            float spec = (pow(ndh, 90.0) * 0.85 + pow(ndh, 18.0) * 0.16) * sh * gloss;
            float fr = pow(1.0 - saturate(dot(n, v)), 3.0);
            float3 r = reflect(rd, n);
            float3 env = envMap(r, mode);
            c = mix(c, env, saturate(fr * 0.62 + 0.07) * gloss * mix(0.55, 1.0, ao));
            c += spec;

            // travelling glint after the unlock
            float band = exp(-pow((p.x * 0.75 + p.y - glint) * 3.2, 2.0));
            c += band * float3(1.0, 0.95, 1.0) * 0.24 * (0.35 + 0.65 * saturate(n.z)) * gloss;

            // gentle filmic shoulder
            c = 1.0 - exp(-c * 1.6);
            float lum = dot(c, float3(0.3, 0.5, 0.2));
            c = saturate(mix(float3(lum), c, 1.22));
            col = c;
            alpha = cov;
        }
    }

    float3 rgb = col * alpha + sc * sa * (1.0 - alpha);
    float a = alpha + sa * (1.0 - alpha);
    return float4(rgb, a);
}
"""

final class PadlockMetalRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    var pipeline: MTLRenderPipelineState?
    let driver: PadlockUnlockDriver
    /// 0 浅色（晨蓝）/ 1 深色（亮紫晶）：主线程经 updateUIView 写，draw 每帧读。
    var colorMode: Float = 0

    init?(view: MTKView, driver: PadlockUnlockDriver) {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else { return nil }
        device = dev; queue = q
        self.driver = driver
        super.init()
        view.device = dev
        do {
            let lib = try dev.makeLibrary(source: padlockShaderSource, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "vmain")
            d.fragmentFunction = lib.makeFunction(name: "fmain")
            d.colorAttachments[0].pixelFormat = view.colorPixelFormat
            pipeline = try dev.makeRenderPipelineState(descriptor: d)
        } catch {
            print("LOCK_SHADER_ERROR: \(error)")
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline, let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else { return }
        let now = PadlockClock.now
        let inter = PadlockInteraction.shared
        inter.step()
        var p = driver.pose(now: now)
        let tap = inter.tapSpin(now)
        p.yaw += Float(inter.yaw + tap.yaw)
        p.pitch += Float(inter.pitch)
        p.scale += Float(tap.pop)

        let s = view.drawableSize
        var u: [SIMD4<Float>] = [
            SIMD4(Float(s.width), Float(s.height), p.yaw, p.pitch),
            SIMD4(p.roll, p.open, p.y, p.scale),
            SIMD4(p.squash, p.glint, colorMode, 0)
        ]
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<SIMD4<Float>>.stride * 3, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}

struct PadlockMetalView: UIViewRepresentable {
    let driver: PadlockUnlockDriver
    var colorScheme: ColorScheme = .light
    final class Coordinator { var renderer: PadlockMetalRenderer? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView()
        v.colorPixelFormat = .bgra8Unorm
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        v.isOpaque = false
        v.backgroundColor = .clear
        v.layer.isOpaque = false
        v.preferredFramesPerSecond = 60
        v.enableSetNeedsDisplay = false
        v.isPaused = false
        v.isUserInteractionEnabled = false
        context.coordinator.renderer = PadlockMetalRenderer(view: v, driver: driver)
        context.coordinator.renderer?.colorMode = colorScheme == .dark ? 1 : 0
        v.delegate = context.coordinator.renderer
        return v
    }
    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.renderer?.colorMode = colorScheme == .dark ? 1 : 0
    }
}

// MARK: - 2D flourish layer (pulse rings + sparkles)

struct PadlockFlourishLayer: View {
    let driver: PadlockUnlockDriver
    var body: some View {
        TimelineView(.animation) { tl in
            let stamp = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let now = PadlockClock.now + stamp * 0
                let side = min(size.width, size.height)
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let tau = now.truncatingRemainder(dividingBy: PadlockClock.period)

                // ambient halo breathing behind the lock (perfect circle)
                let breathe = 0.5 + 0.5 * sin(tau / PadlockClock.period * 4 * .pi)
                let hr = side * (0.30 + 0.012 * breathe)
                let haloTop = DesignTokens.accent.opacity(0.14)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - hr, y: c.y - hr, width: hr * 2, height: hr * 2)),
                         with: .radialGradient(Gradient(colors: [haloTop, DesignTokens.highlightWhite.opacity(0)]),
                                               center: c, startRadius: 0, endRadius: hr))

                if case .unlock(let start) = driver.mode {
                    burst(&ctx, c: c, side: side, x: now - start - PadlockMotion.tOpen, seed: 3, strength: 1)
                }
                for (i, t) in PadlockInteraction.shared.taps.enumerated() {
                    burst(&ctx, c: c, side: side, x: now - t, seed: 20 + i * 7, strength: 0.9)
                }
            }
        }
        .allowsHitTesting(false)
    }

    func burst(_ ctx: inout GraphicsContext, c: CGPoint, side: CGFloat, x: Double, seed: Int, strength: Double) {
        guard x > 0, x < 1.25 else { return }
        let k = x / 1.25
        let ease = 1 - pow(1 - k, 3)
        // two expanding rings
        for j in 0..<2 {
            let kk = max(0, min(1, (x - Double(j) * 0.14) / 1.0))
            guard kk > 0 else { continue }
            let e = 1 - pow(1 - kk, 3)
            let r = side * (0.17 + 0.24 * e)
            let op = (1 - kk) * (1 - kk) * (j == 0 ? 0.75 : 0.4) * strength
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                       with: .color(DesignTokens.highlightWhite.opacity(op)),
                       lineWidth: side * 0.012 * (1 - kk) + 0.6)
        }
        guard strength > 0.6 else { return }
        // sparkles
        for i in 0..<9 {
            let h = hash(i * 13 + seed)
            let h2 = hash(i * 29 + seed * 5 + 1)
            let ang = (Double(i) / 9 + h * 0.08) * 2 * .pi - 0.4
            let dist = side * (0.20 + (0.15 + 0.11 * h2) * ease)
            let pt = CGPoint(x: c.x + cos(ang) * dist, y: c.y + sin(ang) * dist - side * 0.03 * ease)
            let life = sin(.pi * min(1, k * 1.15))
            let sz = side * (0.012 + 0.016 * h2) * life
            guard sz > 0.3 else { continue }
            var star = Path()
            let rot = x * 2.2 + h * 3
            for s in 0..<8 {
                let a = rot + Double(s) * .pi / 4
                let rr = s % 2 == 0 ? sz : sz * 0.3
                let q = CGPoint(x: pt.x + cos(a) * rr, y: pt.y + sin(a) * rr)
                if s == 0 { star.move(to: q) } else { star.addLine(to: q) }
            }
            star.closeSubpath()
            let tint = i % 3 == 0 ? DesignTokens.accent : DesignTokens.highlightWhite
            ctx.fill(star, with: .color(tint.opacity(0.95 * life * strength)))
        }
    }

    func hash(_ n: Int) -> Double {
        let s = sin(Double(n) * 12.9898 + 4.1414) * 43758.5453
        return s - floor(s)
    }
}

// MARK: - Lock screen（参考 ContentView 版式：锁 h*0.345，文案 h*0.765）

/// 应用锁门面：紫晶锁＋文案＋面容按钮。手势沿用参考：点按旋转、拖动查看
///（按下弹簧 response 0.2 / damping 0.6；松手 response 0.3 / damping 0.5）。
struct PadlockLockScreen: View {
    let driver: PadlockUnlockDriver
    /// 正在验证（系统面容弹层在场时按钮置灰防重入）。
    var isVerifying: Bool = false
    /// 验证失败后显示的人话提示；为空不占位。
    var failureText: String? = nil
    var unlockButtonTitle: String
    var onUnlockTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var pressed = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let s = min(w / 393, h / 852)
            let side = min(w, h * 0.50)
            ZStack {
                DesignTokens.pageBackground
                    .ignoresSafeArea()
                RadialGradient(
                    colors: [DesignTokens.accent.opacity(colorScheme == .dark ? 0.12 : 0.07), .clear],
                    center: UnitPoint(x: 0.5, y: 0.345),
                    startRadius: 0,
                    endRadius: side * 0.72
                )
                .ignoresSafeArea()

                PadlockFlourishLayer(driver: driver)
                    .frame(width: side * 1.5, height: side * 1.5)
                    .position(x: w / 2, y: h * 0.345)
                PadlockMetalView(driver: driver, colorScheme: colorScheme)
                    .frame(width: side, height: side)
                    .position(x: w / 2, y: h * 0.345)

                VStack(spacing: 0) {
                    Text("锁得严实，为你而开。")
                        .font(.system(size: 31 * s, weight: .heavy, design: .default))
                        .tracking(-0.8 * s)
                        .lineSpacing(-2)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text("为你放在这里的东西，多一层安静的保护。")
                        .font(.system(size: 15 * s, weight: .regular))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.top, 16 * s)
                    Button {
                        onUnlockTap()
                    } label: {
                        HStack(spacing: 8 * s) {
                            if isVerifying {
                                ProgressView()
                                    .tint(DesignTokens.onAccent)
                            } else {
                                Image(systemName: "faceid")
                                    .font(.system(size: 17 * s, weight: .semibold))
                            }
                            Text(unlockButtonTitle)
                                .font(.system(size: 16 * s, weight: .semibold))
                        }
                        .foregroundStyle(DesignTokens.onAccent)
                        .frame(width: 216 * s, height: 50 * s)
                        .background(
                            Capsule().fill(DesignTokens.accent)
                                .shadow(color: DesignTokens.accent.opacity(0.24), radius: 14 * s, y: 8 * s)
                        )
                        .scaleEffect(pressed ? 0.95 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(isVerifying)
                    .padding(.top, 30 * s)
                    if let failureText {
                        Text(failureText)
                            .font(.system(size: 13 * s))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(DesignTokens.danger)
                            .padding(.top, 14 * s)
                    }
                    Text("点按旋转 · 拖动查看")
                        .font(.system(size: 11 * s))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(DesignTokens.tertiaryText)
                        .padding(.top, 26 * s)
                }
                .position(x: w / 2, y: h * 0.765)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let it = PadlockInteraction.shared
                        if !it.dragging {
                            it.dragging = true
                            it.baseYaw = it.yaw; it.basePitch = it.pitch
                            withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) { pressed = true }
                        }
                        it.yaw = it.baseYaw + Double(v.translation.width / w) * 3.6
                        it.pitch = max(-0.9, min(0.9, it.basePitch + Double(v.translation.height / h) * 2.6))
                    }
                    .onEnded { v in
                        let it = PadlockInteraction.shared
                        it.dragging = false
                        it.vYaw = Double(v.velocity.width / w) * 2.0
                        it.vPitch = 0
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { pressed = false }
                        if abs(v.translation.width) < 8 && abs(v.translation.height) < 8 {
                            it.tap()
                            Haptics.impact(.medium)
                        }
                    }
            )
        }
        .ignoresSafeArea()
    }
}
