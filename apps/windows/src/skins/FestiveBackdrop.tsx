import { useEffect, useRef } from "react";
import type { SkinId } from "../types/attendance";

function rgba(r: number, g: number, b: number, a: number): string {
  return `rgba(${r}, ${g}, ${b}, ${a})`;
}

function drawFivePointStar(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  outerRadius: number,
  color: string
) {
  const innerRadius = outerRadius * 0.42;
  ctx.beginPath();
  for (let i = 0; i < 10; i++) {
    const angle = (i * Math.PI) / 5 - Math.PI / 2;
    const r = i % 2 === 0 ? outerRadius : innerRadius;
    const px = cx + r * Math.cos(angle);
    const py = cy + r * Math.sin(angle);
    if (i === 0) ctx.moveTo(px, py);
    else ctx.lineTo(px, py);
  }
  ctx.closePath();
  ctx.fillStyle = color;
  ctx.fill();
}

function drawFourPointStar(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  radius: number,
  color: string
) {
  ctx.beginPath();
  ctx.moveTo(cx, cy - radius);
  ctx.quadraticCurveTo(cx, cy, cx + radius, cy);
  ctx.quadraticCurveTo(cx, cy, cx, cy + radius);
  ctx.quadraticCurveTo(cx, cy, cx - radius, cy);
  ctx.quadraticCurveTo(cx, cy, cx, cy - radius);
  ctx.closePath();
  ctx.fillStyle = color;
  ctx.fill();
}

function drawSnowflake(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  radius: number,
  color: string,
  lineWidth: number
) {
  ctx.save();
  ctx.strokeStyle = color;
  ctx.lineWidth = lineWidth;
  ctx.lineCap = "round";
  ctx.beginPath();
  for (let arm = 0; arm < 6; arm++) {
    const angle = arm * (Math.PI / 3);
    const cosA = Math.cos(angle);
    const sinA = Math.sin(angle);
    ctx.moveTo(cx, cy);
    ctx.lineTo(cx + radius * cosA, cy + radius * sinA);

    const branchBaseDist = radius * 0.56;
    const branchLength = radius * 0.3;
    const bx = cx + branchBaseDist * cosA;
    const by = cy + branchBaseDist * sinA;
    for (const offset of [-0.55, 0.55]) {
      const bAngle = angle + offset;
      ctx.moveTo(bx, by);
      ctx.lineTo(bx + branchLength * Math.cos(bAngle), by + branchLength * Math.sin(bAngle));
    }
  }
  ctx.stroke();
  ctx.restore();
}

function drawChristmasTree(
  ctx: CanvasRenderingContext2D,
  baseX: number,
  baseY: number,
  height: number,
  pineColor: string,
  goldColor: string,
  berryColor: string,
  goldStroke: string
) {
  const trunkW = height * 0.11;
  const trunkH = height * 0.14;
  ctx.fillStyle = goldStroke;
  ctx.beginPath();
  ctx.roundRect(baseX - trunkW * 0.5, baseY - trunkH, trunkW, trunkH, 1.5);
  ctx.fill();

  const treeTopY = baseY - height;
  const bodyBottomY = baseY - trunkH + 1;
  const tiers: [number, number, number][] = [
    [0.04, 0.42, 0.2],
    [0.26, 0.7, 0.31],
    [0.5, 1.0, 0.41],
  ];

  for (const [topRatio, bottomRatio, halfWidthRatio] of tiers) {
    const tY = treeTopY + (bodyBottomY - treeTopY) * topRatio;
    const bY = treeTopY + (bodyBottomY - treeTopY) * bottomRatio;
    const hw = height * halfWidthRatio;
    ctx.beginPath();
    ctx.moveTo(baseX, tY);
    ctx.lineTo(baseX + hw, bY);
    ctx.quadraticCurveTo(baseX, bY + 3, baseX - hw, bY);
    ctx.closePath();
    ctx.fillStyle = pineColor;
    ctx.fill();
    ctx.strokeStyle = goldStroke;
    ctx.lineWidth = 0.7;
    ctx.stroke();
  }

  drawFivePointStar(ctx, baseX, treeTopY - 1, height * 0.11, goldColor);

  const ornaments: [number, number, boolean][] = [
    [-0.08, 0.34, true],
    [0.1, 0.48, false],
    [-0.14, 0.64, false],
    [0.04, 0.68, true],
    [-0.18, 0.84, true],
    [0.16, 0.86, false],
  ];
  const r = height > 50 ? 2.2 : 1.7;
  for (const [dx, yRatio, isGold] of ornaments) {
    const cx = baseX + height * dx;
    const cy = treeTopY + (bodyBottomY - treeTopY) * yRatio;
    ctx.beginPath();
    ctx.arc(cx, cy, r, 0, Math.PI * 2);
    ctx.fillStyle = isGold ? goldColor : berryColor;
    ctx.fill();
  }
}

function drawGiftBox(
  ctx: CanvasRenderingContext2D,
  left: number,
  bottom: number,
  w: number,
  h: number,
  boxColor: string,
  ribbonColor: string,
  borderColor: string
) {
  const top = bottom - h;
  ctx.fillStyle = boxColor;
  ctx.beginPath();
  ctx.roundRect(left, top, w, h, 2);
  ctx.fill();

  ctx.beginPath();
  ctx.roundRect(left - 1, top, w + 2, Math.max(3.5, h * 0.28), 1.2);
  ctx.fill();

  ctx.strokeStyle = borderColor;
  ctx.lineWidth = 0.7;
  ctx.beginPath();
  ctx.roundRect(left, top, w, h, 2);
  ctx.stroke();

  const ribbonW = Math.max(2.2, w * 0.16);
  ctx.fillStyle = ribbonColor;
  ctx.fillRect(left + w * 0.5 - ribbonW * 0.5, top, ribbonW, h);
  ctx.fillRect(left, top + h * 0.5 - ribbonW * 0.4, w, ribbonW * 0.8);

  const bowX = left + w * 0.5;
  ctx.strokeStyle = ribbonColor;
  ctx.lineWidth = 1.0;
  ctx.beginPath();
  ctx.ellipse(bowX - 2.55, top - 1.9, 2.25, 1.7, 0, 0, Math.PI * 2);
  ctx.stroke();
  ctx.beginPath();
  ctx.ellipse(bowX + 2.55, top - 1.9, 2.25, 1.7, 0, 0, Math.PI * 2);
  ctx.stroke();
}

function drawChristmasBells(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  scale: number,
  goldFill: string,
  goldStroke: string,
  ribbonFill: string,
  ribbonKnot: string,
  holly: string
) {
  for (const side of [-1, 1]) {
    ctx.save();
    ctx.translate(cx + side * 4.5 * scale, cy - 3 * scale);
    ctx.rotate(((side * 18) * Math.PI) / 180);

    ctx.beginPath();
    ctx.moveTo(-3.5 * scale, 0);
    ctx.bezierCurveTo(
      -4.2 * scale,
      5 * scale,
      -5.2 * scale,
      8.5 * scale,
      -6.5 * scale,
      11 * scale
    );
    ctx.quadraticCurveTo(0, 12.6 * scale, 6.5 * scale, 11 * scale);
    ctx.bezierCurveTo(
      5.2 * scale,
      8.5 * scale,
      4.2 * scale,
      5 * scale,
      3.5 * scale,
      0
    );
    ctx.closePath();
    ctx.fillStyle = goldFill;
    ctx.fill();
    ctx.strokeStyle = goldStroke;
    ctx.lineWidth = 1.0 * scale;
    ctx.stroke();

    ctx.beginPath();
    ctx.arc(0, 12.4 * scale, 1.8 * scale, 0, Math.PI * 2);
    ctx.fillStyle = goldStroke;
    ctx.fill();
    ctx.restore();
  }

  ctx.fillStyle = holly;
  ctx.beginPath();
  ctx.ellipse(cx - 6 * scale, cy - 4.4 * scale, 4 * scale, 2.1 * scale, 0, 0, Math.PI * 2);
  ctx.ellipse(cx + 6 * scale, cy - 4.4 * scale, 4 * scale, 2.1 * scale, 0, 0, Math.PI * 2);
  ctx.fill();

  ctx.fillStyle = ribbonFill;
  ctx.beginPath();
  ctx.ellipse(cx - 3.9 * scale, cy - 5.3 * scale, 3.1 * scale, 2.2 * scale, 0, 0, Math.PI * 2);
  ctx.ellipse(cx + 3.9 * scale, cy - 5.3 * scale, 3.1 * scale, 2.2 * scale, 0, 0, Math.PI * 2);
  ctx.fill();

  ctx.fillStyle = ribbonKnot;
  ctx.beginPath();
  ctx.arc(cx, cy - 4.5 * scale, 2.0 * scale, 0, Math.PI * 2);
  ctx.fill();
}

function drawFirework(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  maxRadius: number,
  cycle: number
) {
  const bloom = Math.min(1, cycle / 0.65);
  const ease = 1 - Math.pow(1 - bloom, 3);
  const fade = cycle > 0.72 ? Math.max(0.22, 1 - ((cycle - 0.72) / 0.28) * 0.78) : 1;
  const r = maxRadius * (0.42 + 0.58 * ease);
  const rays = 14;

  ctx.save();
  ctx.lineCap = "round";
  ctx.lineWidth = 1.15;

  for (let i = 0; i < rays; i++) {
    const angle = i * ((2 * Math.PI) / rays);
    const cosA = Math.cos(angle);
    const sinA = Math.sin(angle);
    const innerR = r * 0.24;
    const outerR = i % 2 === 0 ? r : r * 0.76;
    const sx = cx + innerR * cosA;
    const sy = cy + innerR * sinA;
    const ex = cx + outerR * cosA;
    const ey = cy + outerR * sinA;

    ctx.strokeStyle = i % 2 === 0 ? rgba(255, 219, 82, 0.38 * fade) : rgba(255, 173, 97, 0.38 * fade);
    ctx.beginPath();
    ctx.moveTo(sx, sy);
    ctx.lineTo(ex, ey);
    ctx.stroke();

    const tipR = i % 2 === 0 ? 1.8 : 1.35;
    ctx.fillStyle = rgba(255, 219, 82, 0.56 * fade);
    ctx.beginPath();
    ctx.arc(ex, ey, tipR, 0, Math.PI * 2);
    ctx.fill();
  }

  ctx.fillStyle = rgba(255, 219, 82, 0.45 * fade);
  ctx.beginPath();
  ctx.arc(cx, cy, 2.4, 0, Math.PI * 2);
  ctx.fill();
  ctx.restore();
}

function drawFirecrackerString(
  ctx: CanvasRenderingContext2D,
  topX: number,
  topY: number,
  count: number,
  scale: number,
  time: number
) {
  const knotSize = 6.5 * scale;
  const midY = topY + knotSize * 0.5;
  ctx.beginPath();
  ctx.moveTo(topX, topY);
  ctx.lineTo(topX + knotSize * 0.5, midY);
  ctx.lineTo(topX, topY + knotSize);
  ctx.lineTo(topX - knotSize * 0.5, midY);
  ctx.closePath();
  ctx.fillStyle = rgba(224, 28, 36, 0.75);
  ctx.fill();
  ctx.strokeStyle = rgba(255, 219, 82, 0.65);
  ctx.lineWidth = 0.9 * scale;
  ctx.stroke();

  const cordStartY = topY + knotSize;
  const stepY = 7.4 * scale;
  const cordEndY = cordStartY + count * stepY + 6 * scale;

  ctx.save();
  ctx.strokeStyle = rgba(255, 219, 82, 0.55);
  ctx.lineWidth = 1.1 * scale;
  ctx.lineCap = "round";
  ctx.beginPath();
  ctx.moveTo(topX, cordStartY);
  ctx.lineTo(topX, cordEndY);
  ctx.stroke();
  ctx.restore();

  for (let i = 0; i < count; i++) {
    const side = i % 2 === 0 ? -1 : 1;
    const cy = cordStartY + 5 * scale + i * stepY;
    const cx = topX + side * 4.5 * scale;
    const w = 8.2 * scale;
    const h = 3.4 * scale;

    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(((side * 32) * Math.PI) / 180);

    ctx.beginPath();
    ctx.roundRect(-w * 0.5, -h * 0.5, w, h, 1.0 * scale);
    ctx.fillStyle = rgba(224, 28, 36, 0.78);
    ctx.fill();
    ctx.strokeStyle = rgba(255, 219, 82, 0.58);
    ctx.lineWidth = 0.65 * scale;
    ctx.stroke();

    ctx.fillStyle = rgba(255, 219, 82, 0.72);
    ctx.fillRect(w * 0.5 - 1.6 * scale, -h * 0.5, 1.6 * scale, h);
    ctx.restore();
  }

  const sparkScale = 0.75 + 0.35 * Math.abs(Math.sin(time * 5.2));
  drawFourPointStar(
    ctx,
    topX,
    cordEndY + 1.5 * scale,
    3.8 * scale * sparkScale,
    rgba(255, 219, 82, 0.78)
  );
}

function drawAuspiciousCloud(
  ctx: CanvasRenderingContext2D,
  x: number,
  y: number,
  scale: number,
  color: string
) {
  ctx.save();
  ctx.strokeStyle = color;
  ctx.lineWidth = 1.15 * scale;
  ctx.lineCap = "round";
  ctx.beginPath();
  ctx.moveTo(x, y + 10 * scale);
  ctx.bezierCurveTo(x + 4 * scale, y - 2 * scale, x + 14 * scale, y - 1 * scale, x + 18 * scale, y + 4 * scale);
  ctx.bezierCurveTo(x + 22 * scale, y - 3 * scale, x + 31 * scale, y, x + 34 * scale, y + 6 * scale);
  ctx.bezierCurveTo(x + 39 * scale, y + 4 * scale, x + 44 * scale, y + 7 * scale, x + 46 * scale, y + 11 * scale);
  ctx.moveTo(x + 14 * scale, y + 11 * scale);
  ctx.bezierCurveTo(x + 16 * scale, y + 6 * scale, x + 24 * scale, y + 6 * scale, x + 26 * scale, y + 11 * scale);
  ctx.bezierCurveTo(x + 27 * scale, y + 14.5 * scale, x + 22 * scale, y + 15.5 * scale, x + 20 * scale, y + 13.5 * scale);
  ctx.stroke();
  ctx.restore();
}

function drawChristmasBackdrop(
  ctx: CanvasRenderingContext2D,
  width: number,
  height: number,
  time: number
) {
  const crystalColor = rgba(224, 245, 255, 0.24);
  const goldSolid = rgba(252, 212, 77, 0.48);
  const pineTree = rgba(36, 173, 115, 0.36);

  // 1. Snowbank arc along footer floor
  const floorY = height - 48;
  ctx.beginPath();
  ctx.moveTo(0, height);
  ctx.lineTo(0, floorY + 12);
  ctx.bezierCurveTo(width * 0.32, floorY - 4, width * 0.68, floorY + 18, width, floorY + 6);
  ctx.lineTo(width, height);
  ctx.closePath();
  ctx.fillStyle = rgba(235, 247, 255, 0.07);
  ctx.fill();

  // 2. Scalloped pine-and-gold garland along top edge
  const scallops = 7;
  const stepX = width / scallops;
  ctx.save();
  ctx.strokeStyle = rgba(36, 173, 115, 0.32);
  ctx.lineWidth = 1.4;
  ctx.lineCap = "round";
  ctx.beginPath();
  for (let i = 0; i < scallops; i++) {
    const startX = i * stepX;
    const endX = startX + stepX;
    ctx.moveTo(startX, 1.5);
    ctx.quadraticCurveTo((startX + endX) * 0.5, 10.5, endX, 1.5);
  }
  ctx.stroke();
  ctx.restore();

  for (let i = 0; i < scallops; i++) {
    const midX = (i + 0.5) * stepX;
    ctx.beginPath();
    ctx.arc(midX, 6.5, 2.0, 0, Math.PI * 2);
    ctx.fillStyle = i % 2 === 0 ? rgba(252, 212, 77, 0.42) : rgba(245, 82, 87, 0.42);
    ctx.fill();
  }

  // 3. Upper-left golden bells
  drawChristmasBells(
    ctx,
    22,
    58,
    0.72,
    rgba(252, 212, 77, 0.25),
    rgba(252, 212, 77, 0.38),
    rgba(245, 82, 87, 0.36),
    rgba(245, 82, 87, 0.42),
    rgba(36, 173, 115, 0.36)
  );

  // 4. Layered trees & gifts in bottom margins
  drawChristmasTree(
    ctx,
    width - 38,
    height - 52,
    62,
    pineTree,
    goldSolid,
    rgba(245, 82, 87, 0.46),
    rgba(252, 212, 77, 0.18)
  );
  drawGiftBox(
    ctx,
    width - 74,
    height - 52,
    17,
    14,
    rgba(245, 82, 87, 0.34),
    rgba(252, 212, 77, 0.46),
    rgba(252, 212, 77, 0.22)
  );
  drawGiftBox(
    ctx,
    width - 21,
    height - 52,
    13,
    11,
    rgba(252, 212, 77, 0.3),
    rgba(245, 82, 87, 0.42),
    rgba(245, 82, 87, 0.2)
  );

  drawChristmasTree(
    ctx,
    24,
    height - 53,
    40,
    rgba(36, 173, 115, 0.26),
    rgba(252, 212, 77, 0.36),
    rgba(245, 82, 87, 0.34),
    rgba(252, 212, 77, 0.14)
  );
  drawGiftBox(
    ctx,
    38,
    height - 53,
    13,
    10,
    rgba(36, 173, 115, 0.32),
    rgba(252, 212, 77, 0.4),
    rgba(252, 212, 77, 0.18)
  );

  // 5. Crystalline margin snowflakes
  drawSnowflake(ctx, width - 28, 74, 13, crystalColor, 1.1);
  drawSnowflake(ctx, 20, 126, 9.5, crystalColor, 0.95);
  drawSnowflake(ctx, width - 18, 210, 8.0, crystalColor, 0.9);
  drawSnowflake(ctx, 18, height - 122, 10.5, crystalColor, 1.0);
  drawSnowflake(ctx, width - 82, 60, 7.0, crystalColor, 0.85);

  // 6. 26 drifting multi-depth falling snowflakes
  const spanH = height + 24;
  for (let i = 0; i < 26; i++) {
    const xRatio = Math.sin(i * 12.9898 + 1.3) * 0.5 + 0.5;
    const speed = 13 + (i % 5) * 3.8;
    const phaseY = (i * 37) % spanH;
    const sway = Math.sin(time * 0.95 + i * 1.4) * (3.5 + (i % 3) * 1.5);
    const x = xRatio * width + sway;
    const y = ((phaseY + time * speed) % spanH) - 12;
    const radius = i % 4 === 0 ? 2.4 : i % 2 === 0 ? 1.7 : 1.15;
    const alpha = i % 3 === 0 ? 0.34 : 0.22;
    ctx.beginPath();
    ctx.arc(x, y, radius, 0, Math.PI * 2);
    ctx.fillStyle = rgba(235, 247, 255, alpha);
    ctx.fill();
  }
}

function drawSpringFestivalBackdrop(
  ctx: CanvasRenderingContext2D,
  width: number,
  height: number,
  time: number
) {
  const cycle1 = time === 0 ? 0.85 : (time * 0.36) % 1;
  const cycle2 = time === 0 ? 0.92 : (time * 0.36 + 0.45) % 1;
  const cycle3 = time === 0 ? 0.78 : (time * 0.36 + 0.72) % 1;

  drawFirework(ctx, width - 48, 80, 34, cycle1);
  drawFirework(ctx, 56, 74, 24, cycle2);
  drawFirework(ctx, width - 44, height - 82, 26, cycle3);

  drawFirecrackerString(ctx, 15, 54, 7, 0.82, time);
  drawFirecrackerString(ctx, width - 15, 156, 6, 0.78, time + 0.6);

  drawAuspiciousCloud(ctx, 12, height - 74, 0.88, rgba(255, 219, 82, 0.24));

  const flecks: [number, number, number][] = [
    [38, 58, 2.5],
    [width - 32, 54, 2.6],
    [20, 194, 2.1],
    [width - 20, 248, 2.3],
    [24, height - 118, 2.5],
    [width - 78, height - 62, 2.1],
  ];
  ctx.fillStyle = rgba(255, 219, 82, 0.32);
  for (const [cx, cy, r] of flecks) {
    ctx.beginPath();
    ctx.moveTo(cx, cy - r);
    ctx.lineTo(cx + r * 0.72, cy);
    ctx.lineTo(cx, cy + r);
    ctx.lineTo(cx - r * 0.72, cy);
    ctx.closePath();
    ctx.fill();
  }
}

export function PanelSkinBackdrop({
  skin,
  accent,
  secondaryAccent,
}: {
  skin: SkinId;
  accent: string;
  secondaryAccent: string;
}) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas || skin === "default") return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const width = 400;
    const height = 568;
    const dpr = window.devicePixelRatio || 1;
    canvas.width = Math.round(width * dpr);
    canvas.height = Math.round(height * dpr);

    const drawFrame = (timeSecs: number) => {
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, width, height);
      if (skin === "christmas") {
        drawChristmasBackdrop(ctx, width, height, timeSecs);
      } else if (skin === "springFestival") {
        drawSpringFestivalBackdrop(ctx, width, height, timeSecs);
      }
    };

    const motionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
    let rafId: number | null = null;
    let lastDrawMs = 0;
    const startMs = performance.now();
    const frameInterval = 1000 / 24;

    const stopLoop = () => {
      if (rafId !== null) {
        window.cancelAnimationFrame(rafId);
        rafId = null;
      }
    };

    const tick = (nowMs: number) => {
      if (motionQuery.matches || document.visibilityState === "hidden") {
        stopLoop();
        return;
      }
      if (nowMs - lastDrawMs >= frameInterval) {
        lastDrawMs = nowMs;
        drawFrame((nowMs - startMs) / 1000);
      }
      rafId = window.requestAnimationFrame(tick);
    };

    const syncMode = () => {
      stopLoop();
      if (motionQuery.matches) {
        drawFrame(0);
        return;
      }
      drawFrame((performance.now() - startMs) / 1000);
      if (document.visibilityState !== "hidden") {
        rafId = window.requestAnimationFrame(tick);
      }
    };

    const handleVisibility = () => {
      if (document.visibilityState === "hidden") {
        stopLoop();
      } else {
        syncMode();
      }
    };

    syncMode();
    motionQuery.addEventListener("change", syncMode);
    document.addEventListener("visibilitychange", handleVisibility);

    return () => {
      stopLoop();
      motionQuery.removeEventListener("change", syncMode);
      document.removeEventListener("visibilitychange", handleVisibility);
    };
  }, [skin]);

  const ambientPrimary =
    skin === "christmas"
      ? "rgba(16, 185, 129, 0.14)"
      : skin === "springFestival"
        ? "rgba(253, 224, 71, 0.16)"
        : null;
  const ambientSecondary =
    skin === "christmas"
      ? "rgba(217, 119, 6, 0.10)"
      : skin === "springFestival"
        ? "rgba(249, 115, 22, 0.14)"
        : null;
  const topHairline =
    skin === "christmas"
      ? "rgba(52, 211, 153, 0.25)"
      : skin === "springFestival"
        ? "rgba(253, 224, 71, 0.42)"
        : "rgba(255, 255, 255, 0.12)";

  return (
    <div className="absolute inset-0 pointer-events-none overflow-hidden rounded-2xl z-0">
      {ambientPrimary && (
        <div
          className="absolute inset-0"
          style={{
            background: `radial-gradient(circle at 0% 0%, ${ambientPrimary} 0%, transparent 62%)`,
          }}
        />
      )}
      {ambientSecondary && (
        <div
          className="absolute inset-0"
          style={{
            background: `radial-gradient(circle at 100% 100%, ${ambientSecondary} 0%, transparent 60%)`,
          }}
        />
      )}
      <div
        className="absolute inset-0"
        style={{
          background: `radial-gradient(circle at 100% 0%, ${accent}22 0%, transparent 66%)`,
        }}
      />
      <div
        className="absolute inset-0"
        style={{
          background: `radial-gradient(circle at 0% 100%, ${secondaryAccent}14 0%, transparent 58%)`,
        }}
      />
      {skin !== "default" && (
        <canvas ref={canvasRef} className="absolute inset-0 w-full h-full" />
      )}
      <div
        className="absolute top-0 left-0 right-0"
        style={{
          height: skin === "default" ? "0.5px" : "1px",
          background: topHairline,
        }}
      />
    </div>
  );
}

export function HeroSkinOverlay({ skin }: { skin: SkinId }) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas || skin === "default") return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const draw = () => {
      const rect = canvas.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) return;
      const dpr = window.devicePixelRatio || 1;
      canvas.width = Math.round(rect.width * dpr);
      canvas.height = Math.round(rect.height * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, rect.width, rect.height);

      if (skin === "christmas") {
        ctx.save();
        ctx.strokeStyle = rgba(252, 212, 77, 0.27);
        ctx.lineWidth = 1.1;
        ctx.lineCap = "round";
        ctx.beginPath();
        ctx.moveTo(16, 1.2);
        ctx.lineTo(rect.width - 16, 1.2);
        ctx.stroke();
        ctx.restore();

        drawChristmasBells(
          ctx,
          rect.width - 34,
          50,
          1.0,
          rgba(252, 212, 77, 0.25),
          rgba(252, 212, 77, 0.38),
          rgba(245, 87, 92, 0.34),
          rgba(245, 87, 92, 0.4),
          rgba(51, 212, 153, 0.34)
        );
        drawSnowflake(ctx, rect.width - 62, 56, 7.5, rgba(224, 247, 255, 0.22), 0.9);
      } else if (skin === "springFestival") {
        const inset = 7;
        const arm = 10;
        const tick = 4;
        ctx.save();
        ctx.strokeStyle = rgba(252, 219, 87, 0.44);
        ctx.lineWidth = 1.0;
        ctx.lineCap = "square";
        ctx.beginPath();

        // Top-left
        ctx.moveTo(inset, inset + arm);
        ctx.lineTo(inset, inset);
        ctx.lineTo(inset + arm, inset);
        ctx.moveTo(inset + 3, inset + 3 + tick);
        ctx.lineTo(inset + 3, inset + 3);
        ctx.lineTo(inset + 3 + tick, inset + 3);

        // Top-right
        ctx.moveTo(rect.width - inset - arm, inset);
        ctx.lineTo(rect.width - inset, inset);
        ctx.lineTo(rect.width - inset, inset + arm);
        ctx.moveTo(rect.width - inset - 3 - tick, inset + 3);
        ctx.lineTo(rect.width - inset - 3, inset + 3);
        ctx.lineTo(rect.width - inset - 3, inset + 3 + tick);

        // Bottom-left
        ctx.moveTo(inset, rect.height - inset - arm);
        ctx.lineTo(inset, rect.height - inset);
        ctx.lineTo(inset + arm, rect.height - inset);
        ctx.moveTo(inset + 3, rect.height - inset - 3 - tick);
        ctx.lineTo(inset + 3, rect.height - inset - 3);
        ctx.lineTo(inset + 3 + tick, rect.height - inset - 3);

        // Bottom-right
        ctx.moveTo(rect.width - inset - arm, rect.height - inset);
        ctx.lineTo(rect.width - inset, rect.height - inset);
        ctx.lineTo(rect.width - inset, rect.height - inset - arm);
        ctx.moveTo(rect.width - inset - 3 - tick, rect.height - inset - 3);
        ctx.lineTo(rect.width - inset - 3, rect.height - inset - 3);
        ctx.lineTo(rect.width - inset - 3, rect.height - inset - 3 - tick);

        ctx.stroke();
        ctx.restore();

        drawFirework(ctx, rect.width - 36, 50, 20, 0.9);
      }
    };

    draw();
    const observer = new ResizeObserver(draw);
    observer.observe(canvas);
    return () => observer.disconnect();
  }, [skin]);

  if (skin === "default") return null;

  return (
    <canvas
      ref={canvasRef}
      className="absolute inset-0 w-full h-full pointer-events-none rounded-[18px] z-0"
    />
  );
}
