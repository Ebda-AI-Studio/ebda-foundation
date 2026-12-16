import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import {
  SNOW_COUNT,
  SNOW_MAX_FLAKES,
  SNOW_MAX_SIZE_PX,
  SNOW_MIN_SIZE_PX,
  SNOWFLAKE_PATH,
  normalizeSnowDensity,
  snowGate,
  snowflakes,
} from "./snowfall";

const css = readFileSync(new URL("./snow.css", import.meta.url), "utf8");
const ok = {
  enabled: true,
  pathname: "/products",
  reducedMotion: false,
  isPhone: false,
  onPhones: true,
};

describe("snowfall flakes", () => {
  it("low and medium counts stay under the 40 cap, and medium has more than low", () => {
    expect(snowflakes("low").length).toBe(SNOW_COUNT.low);
    expect(snowflakes("medium").length).toBe(SNOW_COUNT.medium);
    expect(SNOW_COUNT.medium).toBeGreaterThan(SNOW_COUNT.low);
    for (const d of ["low", "medium"] as const)
      expect(snowflakes(d).length).toBeLessThanOrEqual(SNOW_MAX_FLAKES);
  });
  it("is deterministic (a server and a client render agree) and varies with the seed", () => {
    expect(snowflakes("low", 7)).toEqual(snowflakes("low", 7));
    expect(snowflakes("low", 7)).not.toEqual(snowflakes("low", 8));
  });
  it("every flake is inside its bounds: size 14-25 px, on screen, slow, symmetric drift, mid-fall at load", () => {
    for (const f of [...snowflakes("low"), ...snowflakes("medium")]) {
      expect(f.size).toBeGreaterThanOrEqual(SNOW_MIN_SIZE_PX);
      expect(f.size).toBeLessThanOrEqual(SNOW_MAX_SIZE_PX);
      expect(f.x).toBeGreaterThanOrEqual(0);
      expect(f.x).toBeLessThanOrEqual(100);
      expect(f.duration).toBeGreaterThanOrEqual(9);
      expect(f.delay).toBeLessThanOrEqual(0);
      expect(Math.abs(f.drift)).toBeLessThanOrEqual(60);
      expect(f.opacity).toBeGreaterThan(0.4);
    }
    const drifts = snowflakes("medium").map((f) => Math.sign(f.drift));
    expect(drifts).toContain(1);
    expect(drifts).toContain(-1);
  });
  it("an unknown density is low", () => {
    expect(normalizeSnowDensity("heavy")).toBe("low");
    expect(normalizeSnowDensity(undefined)).toBe("low");
    expect(normalizeSnowDensity("medium")).toBe("medium");
  });
  it("the flake is one stroke path", () => {
    expect(SNOWFLAKE_PATH.startsWith("M")).toBe(true);
  });
});

describe("snowGate: when the snow may render", () => {
  it("on only when the switch is on", () => {
    expect(snowGate(ok)).toBe(true);
    expect(snowGate({ ...ok, enabled: false })).toBe(false);
    expect(snowGate({ ...ok, enabled: undefined })).toBe(false);
    expect(snowGate({ ...ok, enabled: null })).toBe(false);
  });
  it("reduced motion = nothing", () => {
    expect(snowGate({ ...ok, reducedMotion: true })).toBe(false);
  });
  it("never on checkout, cart, account, auth or order pages, with or without a language or store prefix", () => {
    for (const p of [
      "/checkout",
      "/cart",
      "/account/orders",
      "/auth/login",
      "/orders/123",
      "/en/checkout",
      "/shop/cart",
      "/ar/account",
      // the guest order-status page: status, total, InstaPay transfer instructions (review of #355)
      "/o/x",
      "/ar/o/x",
      "/en/o/x",
      "/my-shop/o/abc123",
      "/review/o1/p1",
      "/returns",
      "/en/returns",
      "/pay/1",
      "/invoice/1",
      "/track/1",
      "/affiliate",
    ])
      expect(snowGate({ ...ok, pathname: p }), p).toBe(false);
    for (const p of [
      "/",
      "/products",
      "/en/products",
      "/shop/products/abc",
      "/products/checkout-bag",
    ])
      expect(snowGate({ ...ok, pathname: p }), p).toBe(true);
  });
  it("phones follow the merchant choice, and default to on", () => {
    expect(snowGate({ ...ok, isPhone: true, onPhones: false })).toBe(false);
    expect(snowGate({ ...ok, isPhone: true, onPhones: true })).toBe(true);
    expect(snowGate({ ...ok, isPhone: true, onPhones: undefined })).toBe(true);
    expect(snowGate({ ...ok, isPhone: false, onPhones: false })).toBe(true);
  });
});

describe("snow.css contract", () => {
  it("the layer never blocks a click and sits fixed over the page (no layout shift)", () => {
    expect(css).toMatch(/\.ebda-snow\s*\{[^}]*position:\s*fixed/);
    expect(css).toMatch(/\.ebda-snow\s*\{[^}]*pointer-events:\s*none/);
    expect(css).toMatch(/\.ebda-snow\s*\{[^}]*contain:/);
  });
  it("moves with transform only, pauses on data-paused, and disappears for reduced motion", () => {
    expect(css).toMatch(
      /@keyframes ebda-snow-fall\s*\{\s*to\s*\{\s*transform:/,
    );
    expect(css).not.toMatch(
      /@keyframes ebda-snow-fall[^@]*\b(top|left|margin|width|height)\s*:/,
    );
    expect(css).toMatch(
      /data-paused=["']true["']\]\s*\.ebda-flake\s*\{[^}]*animation-play-state:\s*paused/,
    );
    expect(css).toMatch(
      /prefers-reduced-motion:\s*reduce\)\s*\{\s*\.ebda-snow\s*\{\s*display:\s*none/,
    );
  });
  it("is RTL-safe: the start edge is logical", () => {
    expect(css).toContain("inset-inline-start");
    expect(css).not.toMatch(/\bleft\s*:/);
  });
});
