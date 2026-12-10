"""Compare ProStreet source projections with the native MW stock layouts.

Donor-only baseline: 0/31 source matches (exit 1), 31/31 donor matches.
Plain source projection: 31/31 source matches; production sidecars: 21/31.
Ten explicit sibling overrides retain their retail-derived records. Off: 31/31 donors.
Off-grid torque: maximum error 0.000030329 lb-ft over 7936 points (limit 0.0001).
Broken linear nine-sample control: 37.04590 lb-ft, DBR9 at 2088.716 RPM.
The existing 279-point sample comparison is retained.

Round-two control -> fixed native stock bars and their inputs:
F1 speed 0.95970 -> 0.90783 (109.25107 -> 107.33191 m/s).
F1 handling 0.00000 -> 0.00000 (authored 25, retail minimum 36).
GTO65 acceleration 0.48750 -> 0.33750 (stock nitrous 2.5 -> 0 s).
The same check fails with the round-two layouts and uncapped estimate.

Race ECU multiplier (limit 0.002, five speeds per car):
McLaren F1 max error 0.0000423, absolute cutoff control 0.9995835.
BMW M3 E92 max error 0.0000020, absolute cutoff control 0.9935897.
Road-speed cutoff throttle, original -> fixed: DBR9 0.999984 -> 0.000000
at 289.84 km/h. The control uses the translated, capped MW speedometer.
"""
import ctypes as ct
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / 'tools'), str(Path(__file__).resolve().parent)]
from setup_kit import car_performance, ps_attrib
from setup_kit.car_convert import FitAttributes, FormatError, hash32
from setup_kit.input_paths import input_path
from test_car_performance import FIELDS, Record, layout, ref

DONOR_SLOTS = {
    'transmission': (0x6c,),
    'induction': (8, 0xc, 0x14),
    'chassis': (0x68,),
    'brakes': (0, 4),
}


def ecu_library(work):
    # Use both retail paths as shipped, including the indicated-speed cap.
    translated = []
    for shard, address in ((0, '00401D70'), (5, '00452940'),
                           (30, '006269B0'), (34, '0066C610'),
                           (37, '00692640'), (37, '00692840')):
        path = ROOT / f'recomp/out/speed_{shard:02d}.c'
        match = re.search(rf'^void f_{address}(?:_orig)?\(Cpu[^\n]*\n.*?^}}', path.read_text(), re.M | re.S)
        assert match, (path.name, address)
        function = match[0]
        if address == '00692840':
            function = re.sub(r'^void f_00692840(?:_orig)?\(', 'void f_00692840_orig(', function)
        translated.append(function)
    header = (ROOT / 'runtime/car_performance_attrib_impl.h').read_text()
    production = header[header.index('typedef struct PerformanceAllocation'):header.index('static void performance_link')]
    production += header[header.index('static void performance_bind_road_limiter'):header.index('static int apply_performance')]
    harness = r'''
#include "runtime.h"
#include "car_performance.h"
#include <assert.h>
#include <stdlib.h>
#include <strings.h>

static uint8_t memory[0x9205e4];
uint8_t *G = memory;
enum { RACER = 0x500, ENGINE = 0x800, VTABLE = 0x900, STACK = 0x400 };
enum { VEHICLE = 0xa00, TRANSMISSION = 0xb00, TIRES = 0xc00, BLEND = 0xd00, PARENT = 0xe00, BLENDED_ENGINE = 0xf00 };
enum { GET_GEAR = 1, GET_SPEED, GET_TUNINGS };
enum { PVEHICLE_VTABLE = 0x8aa828 };
static float vehicle_speed;

void f_00692640(Cpu *c);
void f_00692840_orig(Cpu *c);
static void fail(const char *message) { (void)message; abort(); }
static uint32_t gmalloc(uint32_t size) { (void)size; abort(); }
static void gfree(uint32_t address) { (void)address; abort(); }
void f_00672FE0_orig(Cpu *c) { (void)c; abort(); }

void dispatch(Cpu *c, uint32_t target) {
    if (target==GET_TUNINGS) {
        assert(c->ecx==VEHICLE);
        c->eax=0;
        c->esp+=4;
        return;
    }
    assert(c->ecx == RACER + 0x4c);
    switch (target) {
        case GET_GEAR: c->eax = M32(RACER+0x84); break;
        case GET_SPEED:
            if (M32(RACER+0x48)) { f_00692640(c); return; }
            x87_push(c, vehicle_speed);
            break;
        default: assert(0);
    }
    c->esp += 4;
}

TRANSLATED
PRODUCTION

static void init_racer(const void *engine, float speed, unsigned gear) {
    memcpy(G + ENGINE, engine, 0x60);
    M32(RACER + 0x14c) = ENGINE;
    M32(RACER + 0x148) = 0;
    M8(RACER + 0x154) = 0;
    M32(RACER + 0x4c) = VTABLE;
    M32(RACER + 0x84) = gear;
    M32(VTABLE + 4) = GET_GEAR;
    M32(VTABLE + 0x18) = GET_SPEED;
    MF32(RACER + 0x8c) = 0.75f;
    // Retail MW constants referenced by DoECU.
    MF32(0x890958) = 0.44703f;
    MF32(0x890968) = 0.0f;
    MF32(0x89096c) = 1.0f;
    vehicle_speed = speed;
}

static float run_ecu(void (*ecu)(Cpu *)) {
    Cpu cpu = {.ecx = RACER, .esp = STACK, .cw = 0x37f};
    ecu(&cpu);
    assert(cpu.esp == STACK + 4 && cpu.top == 0);
    return MF32(RACER + 0x8c) / 0.75f;
}

float probe_ecu(const void *engine, float speed) {
    M32(RACER + 0x48) = 0;
    init_racer(engine,speed,2);
    return run_ecu(f_00692840_orig);
}

float probe_road_ecu(const CarPerformance *record,const char *name,const void *engine,
                     float speed,unsigned gear,unsigned blended,unsigned original) {
    init_racer(engine,speed,gear);
    M32(RACER + 0x48) = VEHICLE;
    M32(VEHICLE) = PVEHICLE_VTABLE;
    MF32(VEHICLE + 0x74) = speed;
    M32(PVEHICLE_VTABLE + 0xcc) = GET_TUNINGS;
    M32(RACER + 0x160) = TRANSMISSION;
    M32(RACER + 0x174) = TIRES;
    M16(TRANSMISSION) = M16(TRANSMISSION + 2) = 3;
    M16(TRANSMISSION + 4) = 4;
    MF32(TRANSMISSION + 0x10) = MF32(TRANSMISSION + 0x80) = 1;
    MF32(TIRES + 0x30) = MF32(TIRES + 0x34) = 26; // 0.3302 m radius.
    float idle=MF32(ENGINE + 0x5c), redline=MF32(ENGINE + 0x58);
    MF32(RACER + 0xf4) = idle*0.10471976f + speed*(redline-idle)/(0.3302f*redline);
    MF32(0x890dc4) = 0.01f;
    MF32(0x897188) = 0.002f;
    MF32(0x8a9388) = 0.0254f;
    MF32(0x8933d4) = 0.5f;
    MF32(0x8a9398) = 0.10471976f;
    MF32(0x8a9394) = 9.549296f;
    if (blended) {
        M32(RACER+0x148) = BLEND;
        M32(RACER+0x14c) = BLENDED_ENGINE;
        M8(RACER+0x154) = 1;
        M32(BLEND+0x10) = PARENT;
        M32(PARENT+0x18) = ENGINE;
        memcpy(G+BLENDED_ENGINE,engine,0x60);
    }
    performance_bind_road_limiter(1,ENGINE,record,name);
    float multiplier=run_ecu(original ? f_00692840_orig : f_00692840);
    performance_release(1);
    assert(!performance_road_limiters);
    return multiplier;
}
'''
    path = work / 'ecu.c'
    path.write_text(harness.replace('TRANSLATED', '\n\n'.join(translated)).replace('PRODUCTION', production))
    binary = work / 'ecu.dylib'
    subprocess.run(['clang', '-std=c11', '-Wno-parentheses-equality', '-dynamiclib',
                    '-I', str(ROOT / 'recomp'), '-I', str(ROOT / 'runtime'),
                    str(path), str(ROOT / 'runtime/car_performance.c'), '-o', str(binary)], check=True)
    lib = ct.CDLL(str(binary))
    lib.probe_ecu.argtypes = [ct.c_void_p, ct.c_float]
    lib.probe_ecu.restype = ct.c_float
    lib.probe_road_ecu.argtypes = [ct.POINTER(Record), ct.c_char_p, ct.c_void_p, ct.c_float,
                                  ct.c_uint, ct.c_uint, ct.c_uint]
    lib.probe_road_ecu.restype = ct.c_float
    return lib


def check_speed_limiter(ecu, source, car, engine):
    vehicle = source.linked_key('pvehicle', ps_attrib.pvehicle_key(source, car), 'vehicle')
    limits = source.raw('vehicle', vehicle, 'SPEED_LIMITER')
    mph_to_mps = ct.c_float(0.44703).value
    onset, cutoff = (ct.c_float(mph * mph_to_mps).value for mph in struct.unpack('<2f', limits))
    width = cutoff - onset
    assert 0 < onset < cutoff, car
    speeds = [ct.c_float(onset + fraction * width).value for fraction in (-0.25, 0.25, 0.5, 0.75, 1)]
    # ProStreet 0x488BBC uses the absolute onset and cutoff.
    expected = [1 - min(1, max(0, (speed - onset) / width)) for speed in speeds]
    # Replace only MW's ramp width with the source cutoff in mph.
    broken_engine = engine[:0x38] + limits[4:] + engine[0x3c:]
    actual = [ecu.probe_ecu(engine, speed) for speed in speeds]
    broken = [ecu.probe_ecu(broken_engine, speed) for speed in speeds]
    errors = [abs(a - e) for a, e in zip(actual, expected)]
    broken_errors = [abs(a - e) for a, e in zip(broken, expected)]
    print(f'Race ECU {car}: max error {max(errors):.7f}, absolute cutoff control {max(broken_errors):.7f}')
    tolerance = 0.002
    assert all(error <= tolerance for error in errors), (car, speeds, actual, expected)
    assert max(broken_errors) > tolerance, (car, speeds, broken, expected)


def check_road_speed_limiter(ecu, lib, record, native, car, donor, limits):
    stock = layout(native, 'engine', ref(native, hash32(donor.lower()), 'engine', '<'), 0x60)
    engine = ct.create_string_buffer(stock)
    lib.car_performance_layout(ct.byref(record), 0, False, stock, stock, engine)
    onset, cutoff = (mph * ct.c_float(0.44703).value for mph in struct.unpack('<2f', limits))

    def probe(name, speed, gear=2, blended=False, original=False):
        return ecu.probe_road_ecu(ct.byref(record), name.encode(), engine, speed, gear, blended, original)

    at_cutoff = cutoff + 0.001
    actual = probe(car, at_cutoff)
    broken = probe(car, at_cutoff, original=True)
    print(f'Road-speed ECU {car}: throttle at {cutoff*3.6:.2f} km/h cutoff {actual:.6f}, original {broken:.6f}')
    assert actual == 0 and broken >= 0.998
    assert abs(probe(car, (onset + cutoff) / 2, blended=True) - 0.5) <= 0.002
    assert probe(car, 100 / 3.6) == probe(car, 100 / 3.6, original=True) == 1
    assert probe(car, at_cutoff, gear=1) == 1
    for other in ('EUROPA', 'MR2', 'BMWM3E92'):
        assert probe(other, 100 / 3.6) == probe(other, 100 / 3.6, original=True) == 1
        assert probe(other, at_cutoff) == broken


def rating_inputs(lib, source, mw, rows, work):
    def stock_layout(car, cls):
        row = next(row for row in rows if row['origin']['folder'] == car)
        donor = row['donors']['model']
        retail = hash32(donor.lower())
        data = ps_attrib.performance(source, mw, car, donor)
        record = Record()
        with (work / 'rating.BIN').open('w+b') as handle:
            handle.write(data)
            handle.flush()
            assert lib.car_performance_read(handle.fileno(), hash32(car.lower()), retail, ct.byref(record)) == 0
        record.source = 1
        if cls == 'pvehicle':
            body = ct.create_string_buffer(layout(mw, cls, retail, 0x50))
            handling = ct.create_string_buffer(16)
            lib.car_performance_body(ct.byref(record), body, handling)
            return handling.raw
        link, size = {'engine': (0, 0x60), 'nos': (6, 0x20)}[cls]
        stock = layout(mw, cls, ref(mw, retail, cls, '<'), size)
        projected = ct.create_string_buffer(stock)
        lib.car_performance_layout(ct.byref(record), link, False, stock, stock, projected)
        return projected.raw

    # These inputs feed the retail speed clamp, handling bar and acceleration run.
    engine = stock_layout('MCLARENF1', 'engine')
    cutoff = lib.car_performance_clamp_top_speed(engine, 109.251068)
    handling = struct.unpack_from('<f', stock_layout('MCLARENF1', 'pvehicle'), 8)[0]
    nitrous = struct.unpack_from('<f', stock_layout('GTO65', 'nos'), 0x10)[0]
    print(f'Rating inputs: F1 top speed {cutoff:.5f} m/s, F1 handling {handling:g}, GTO65 nitrous {nitrous:g} s')
    assert abs(cutoff - 240.1 * 0.44703) < 0.00001
    assert handling == 25
    assert nitrous == 0
    ecu = ecu_library(work)
    check_speed_limiter(ecu, source, 'MCLARENF1', engine)
    check_speed_limiter(ecu, source, 'BMWM3E92', stock_layout('BMWM3E92', 'engine'))
    return ecu


def reference_torque(source, vehicle, idle, limit, rpms=None):
    # This reader uses the stock vehicle's layout and relocation sites directly.
    vault, record = source.collections[hash32('vehicle'), vehicle]
    dep, at = vault.pointer(0, record + 28)
    start = at + 0x68
    x0, x1, y0, y1 = struct.unpack_from('<4f', vault.buffers[dep], start)
    points = struct.unpack_from('<I', vault.buffers[dep], start + 20)[0]

    def vector(relative):
        idx, pos = vault.pointer(dep, start + relative)
        return struct.unpack_from(f'<{points}f', vault.buffers[idx], pos)

    knots, heights, curvature = vector(16), vector(24), vector(32)
    spacing = (limit - idle) / 8
    values = []
    for rpm in (rpms if rpms is not None else [idle + spacing * i for i in range(9)]):
        if rpm >= x1:
            normalized = heights[-1]
        elif rpm <= x0:
            normalized = heights[0]
        else:
            time = (rpm - x0) / (x1 - x0)
            right = next(i for i, knot in enumerate(knots) if time < knot)
            left = right - 1
            interval = knots[right] - knots[left]
            t = (time - knots[left]) / interval
            normalized = heights[left] + t * (heights[right] - heights[left])
            normalized -= (interval * interval * t * (1 - t) *
                           ((2 - t) * curvature[left] + (1 + t) * curvature[right]) / 6)
        value = y0 + normalized * (y1 - y0)
        values.append(value * rpm / x0 if 0 < rpm < x0 else value)
    return values if rpms is not None else struct.pack('<9f', *values)


def native_inputs(lib, source, mw, row, record, enabled, *, verify_kits=True):
    car, donor = row['origin']['folder'].lower(), row['donors']['model'].lower()
    own, retail = hash32(car), hash32(donor)
    if (hash32('pvehicle'), own) not in source.collections:
        own = hash32('dlcbp_' + car)
    vehicle = ref(source, own, 'vehicle', '<')

    def raw(name):
        return source.raw('vehicle', vehicle, name)

    donor_inputs, source_inputs, live_inputs = [], [], []

    old = layout(mw, 'pvehicle', retail, 0x50)
    actual = ct.create_string_buffer(old)
    donor_handling = struct.pack('<4H', 2, 2, 4, 0) + mw.raw('pvehicle', retail, 'HandlingRating')
    handling = ct.create_string_buffer(donor_handling)
    if enabled:
        lib.car_performance_body(ct.byref(record), actual, handling)
    source_inputs.extend((raw('TENSOR_SCALE') + old[16:0x38] + raw('MASS') + old[0x3c:],
                          donor_handling[:8] + source.raw('pvehicle', own, 'HandlingRating')))
    donor_inputs.extend((old, donor_handling))
    live_inputs.extend((actual.raw[:len(old)], handling.raw[:16]))

    for i, (cls, size, fields) in enumerate(FIELDS):
        old = layout(mw, cls, ref(mw, retail, cls, '<'), size)
        actual = ct.create_string_buffer(old)
        if enabled:
            lib.car_performance_layout(ct.byref(record), i, False, old, old, actual)
            refs = mw.raw('pvehicle', retail, cls)
            tiers = list(struct.iter_unpack('<3I', refs))
            indices = (ct.c_uint * 3)()
            assert lib.car_performance_tiers(ct.byref(record), i, len(tiers), indices) == len(tiers)
            assert list(indices) == [0, 1, 2]
            for _, endpoint_key, _ in tiers[1:]:
                endpoint = layout(mw, cls, endpoint_key, size)
                installed = ct.create_string_buffer(endpoint)
                lib.car_performance_layout(ct.byref(record), i, True, old, endpoint, installed)
                for offset in DONOR_SLOTS.get(cls, ()) if verify_kits else ():
                    assert installed.raw[offset:offset + 4] == endpoint[offset:offset + 4], (car, cls, offset)
        expected = bytearray(old)
        for name, (offset, _) in fields.items():
            if cls == 'engine' and name == 'TORQUE':
                idle = struct.unpack('<f', raw('IDLE'))[0]
                limit = struct.unpack('<f', raw('MAX_RPM'))[0]
                expected[:8] = struct.pack('<4H', 9, 9, 4, 0)
                value = reference_torque(source, vehicle, idle, limit)
            elif name == 'GEAR_RATIO':
                gears = raw(name)
                expected[:8] = struct.pack('<4H', 9, len(gears) // 4, 4, 0)
                value = gears.ljust(36, b'\0')
            elif name == 'GEAR_EFFICIENCY':
                expected[0x40:0x48] = struct.pack('<4H', 9, 9, 4, 0)
                value = raw(name)[:36]
            elif name == 'ENGINE_BRAKING':
                expected[0x3c:0x44] = struct.pack('<4H', 3, 3, 4, 0)
                value = raw(name)
            elif name == 'DIFFERENTIAL':
                expected[0x2c:0x34] = struct.pack('<4H', 3, 3, 4, 0)
                value = raw(name)
            elif name == 'BRAKES':
                value = struct.pack('<2f', *(v * 0.25 for v in struct.unpack('<2f', raw(name))))
            elif name == 'STEERING':
                value = raw(name)[:4]
            elif name in ('TORQUE_CONVERTER', 'VACUUM', 'SPOOL', 'PSI', 'AERO_COEFFICIENT', 'BRAKE_LOCK'):
                continue
            else:
                value = raw(name)
            expected[offset:offset + len(value)] = value
        if cls == 'engine':
            expected[0x2c:0x34] = struct.pack('<4H', 2, 2, 4, 0)
            onset, cutoff = struct.unpack('<2f', raw('SPEED_LIMITER'))
            struct.pack_into('<2f', expected, 0x34, onset, cutoff - onset)
        donor_inputs.append(old)
        source_inputs.append(expected)
        live_inputs.append(actual.raw[:size])

    # The source has no stocked nitrous. Native installed tiers keep donor kits.
    try:
        source_nos = raw('NOS')
    except FormatError as exc:
        assert str(exc) == 'fit field absent: NOS', car
    else:
        nos_class, nos_key, _ = struct.unpack('<3I', source_nos)
        assert nos_class == hash32('nos') and layout(source, 'nos', nos_key, 32) == bytes(32), car
    nos_tiers = list(struct.iter_unpack('<3I', mw.raw('pvehicle', retail, 'nos')))
    old = layout(mw, 'nos', nos_tiers[0][1], 0x20)
    actual = ct.create_string_buffer(old)
    if enabled:
        assert record.version in (1, 3, 4)
        indices = (ct.c_uint * 3)()
        count = lib.car_performance_tiers(ct.byref(record), 6, len(nos_tiers), indices)
        assert list(indices[:count]) == ([0, 0, 1] if len(nos_tiers) == 2 else list(range(len(nos_tiers))))
        lib.car_performance_layout(ct.byref(record), 6, False, old, old, actual)
        for index in indices[1:count]:
            endpoint = layout(mw, 'nos', nos_tiers[index][1], 0x20)
            installed = ct.create_string_buffer(endpoint)
            lib.car_performance_layout(ct.byref(record), 6, True, old, endpoint, installed)
            if verify_kits:
                assert installed.raw[:0x20] == endpoint, car
    donor_inputs.append(old)
    source_inputs.append(bytes(0x20))
    live_inputs.append(actual.raw[:0x20])
    return live_inputs == source_inputs, live_inputs == donor_inputs



def torque_hook_library(work):
    # Compile the production binding, teardown and guest hook verbatim. The
    # original-function sentinel proves that fallback preserves the full Cpu.
    header = (ROOT / 'runtime/car_performance_attrib_impl.h').read_text()
    prefix = header[header.index('typedef struct PerformanceAllocation'):header.index('static void performance_link')]
    harness = r'''
#include "runtime.h"
#include "car_performance.h"
#include <assert.h>
#include <stdlib.h>
#include <strings.h>
uint8_t memory[4096], *G=memory;
static void fail(const char *message) { (void)message; abort(); }
static uint32_t gmalloc(uint32_t size) { (void)size; return 0x900; }
static void gfree(uint32_t address) { (void)address; }
void f_00672FE0_orig(Cpu *c) {
    c->eax=0x12345678;
    x87_push(c,-123.25);
    c->esp+=4;
}
PRODUCTION_PREFIX
void probe_bind(const CarPerformance *record) {
    performance_release(1);
    performance_release(2);
    performance_alloc(1,16);
    performance_bind_torque(1,0x300,record);
    performance_bind_torque(2,0x700,record);
}
void probe_release(unsigned vault) { performance_release(vault); }
int probe_brake_binding(const CarPerformance *record) {
    performance_release(3);
    performance_bind_brakes(3,0x300,record);
    memset(memory,0,sizeof memory);
    M32(0x204)=0x500;
    M32(0x518)=0x400;
    M32(0x510)=0x600;
    M32(0x618)=0x300;
    M8(0x210)=1;
    int result=(car85_brake_curves(0x200,0x400)==record);
    assert(car85_has_brake_curves==result);
    assert(!car85_brake_curves(0x200,0x800));
    M32(0x518)=0x300;
    M8(0x210)=0;
    assert((car85_brake_curves(0x200,0x300)==record)==result);
    performance_release(3);
    assert(!car85_has_brake_curves && !car85_brake_curves(0x200,0x300));
    return result;
}
float probe_torque(const void *layout,float rpm,unsigned mode) {
    memset(memory,0,sizeof memory);
    memcpy(G+0x300,layout,0x60);
    memcpy(G+0x400,layout,0x60);
    memcpy(G+0x700,layout,0x60);
    Cpu cpu={.esp=0x100,.top=3,.ebx=7,.esi=8,.edi=9,.ebp=10,.cw=0x37f};
    Cpu *c=&cpu;
    M32(0x104)=0x200; MF32(0x108)=rpm;
    M32(0x208)=mode==1 ? 0x400 : mode==2 ? 0x700 : mode==3 ? 0x800 : 0x300;
    if (mode==1) {
        M32(0x204)=0x500; M8(0x210)=1;
        M32(0x510)=0x600; M32(0x618)=0x300;
    }
    Cpu original=cpu, expected=cpu;
    f_00672FE0_orig(&expected);
    f_00672FE0(c);
    if (ST(0)==-123.25) assert(!memcmp(&cpu,&expected,sizeof cpu));
    else {
        assert(cpu.esp==original.esp+4 && cpu.top==2);
        original.esp=cpu.esp; original.top=cpu.top; original.st[2]=cpu.st[2];
        assert(!memcmp(&cpu,&original,sizeof cpu));
    }
    return (float)ST(0);
}
'''.replace('PRODUCTION_PREFIX', prefix)
    path = work / 'torque_hook.c'
    path.write_text(harness)
    binary = work / 'torque_hook.dylib'
    subprocess.run(['clang', '-std=c11', '-Wall', '-Wextra', '-Werror', '-dynamiclib',
                    '-I', str(ROOT / 'recomp'), '-I', str(ROOT / 'runtime'), str(path),
                    str(ROOT / 'runtime/car_performance.c'), '-o', str(binary)], check=True)
    lib = ct.CDLL(str(binary))
    lib.probe_bind.argtypes = [ct.POINTER(Record)]
    lib.probe_release.argtypes = [ct.c_uint]
    lib.probe_brake_binding.argtypes = [ct.POINTER(Record)]
    lib.probe_torque.argtypes = [ct.c_void_p, ct.c_float, ct.c_uint]
    lib.probe_torque.restype = ct.c_float
    return lib


def malformed_splines(lib, work, data, car, donor):
    def changed(offset, fmt, *values):
        bad = bytearray(data)
        struct.pack_into(fmt, bad, offset, *values)
        return bad
    count = struct.unpack_from('<I', data, 328)[0]
    cases = [data[:-1], data + bytes(4), changed(0, '<4s', b'CPF5'),
             changed(4, '<I', len(data)-4), changed(328, '<I', 1), changed(328, '<I', 65),
             changed(312, '<f', float('nan')), changed(316, '<f', 0),
             changed(320, '<2f', 2, 1), changed(332, '<f', .1),
             changed(336, '<f', 0), changed(332+4*(count-1), '<f', .9),
             changed(332+4*count, '<f', float('inf')),
             changed(332+8*count, '<f', float('nan'))]
    for bad in cases:
        with (work / 'malformed.BIN').open('w+b') as handle:
            handle.write(bad)
            handle.flush()
            assert lib.car_performance_read(handle.fileno(), hash32(car.lower()),
                                            hash32(donor.lower()), ct.byref(Record())) == -1
    return len(cases)

def main():
    assert sys.argv[1:] in ([], ['--linear-control'])
    linear_control = bool(sys.argv[1:])
    source_path = input_path('Need for Speed ProStreet/GLOBAL/ATTRIBUTES.BIN')
    mw_root = Path(os.environ.get('NFS_GAME', ROOT.parent / 'Need For Speed Most Wanted Black Edition'))
    donor_path = mw_root / 'GLOBAL/attributes.bin'
    if not (source_path.is_file() and donor_path.is_file()):
        print('SKIP: ProStreet PC or MW attributes unavailable')
        return 3
    source_bytes, donor_bytes = source_path.read_bytes(), donor_path.read_bytes()
    source, mw = FitAttributes(source_bytes), FitAttributes(donor_bytes)
    rows = [r for r in json.loads((ROOT / 'tools/setup_kit/car_selections.json').read_bytes())
            if r['origin']['game'] == 'prostreet']
    assert len(rows) == len({r['origin']['folder'] for r in rows}) == 31

    with tempfile.TemporaryDirectory(prefix='ps-performance-') as td:
        work = Path(td)
        binary = work / 'performance.dylib'
        subprocess.run(['clang', '-std=c11', '-Wall', '-Wextra', '-Werror', '-dynamiclib',
                        str(ROOT / 'runtime/car_performance.c'), '-o', str(binary)], check=True)
        lib = ct.CDLL(str(binary))
        lib.car_performance_read.argtypes = [ct.c_int, ct.c_uint32, ct.c_uint32, ct.POINTER(Record)]
        lib.car_performance_body.argtypes = [ct.POINTER(Record), ct.c_void_p, ct.c_void_p]
        lib.car_performance_tiers.argtypes = [ct.POINTER(Record), ct.c_uint, ct.c_uint, ct.POINTER(ct.c_uint)]
        lib.car_performance_layout.argtypes = [ct.POINTER(Record), ct.c_uint, ct.c_int,
                                              ct.c_void_p, ct.c_void_p, ct.c_void_p]
        lib.car_performance_clamp_top_speed.argtypes = [ct.c_void_p, ct.c_float]
        lib.car_performance_clamp_top_speed.restype = ct.c_float
        ecu = rating_inputs(lib, source, mw, rows, work)
        hook = torque_hook_library(work)
        lib.car_performance_torque.argtypes = [ct.POINTER(Record), ct.c_void_p, ct.c_float,
                                               ct.POINTER(ct.c_float)]
        siblings = {'997GT2', '997GT3', 'CTSV', 'IS350', 'LANCEREVOX',
                    'MUSTANG03', 'RS4', 'S3', 'S4', 'TTN'}
        assert {r['origin']['folder'] for r in rows if r['origin']['folder'] in car_performance.SIBLINGS} == siblings
        on, off, production, overridden = [], [], [], []
        worst, broken_worst, sample_worst = (0, '', 0), (0, '', 0), 0
        points = samples = 0
        for row in rows:
            car, donor = row['origin']['folder'], row['donors']['model']
            record = Record()
            output = ps_attrib.source_performance(source, mw, car, donor)
            def read(data):
                result = Record()
                with (work / 'PERFORMANCE.BIN').open('w+b') as handle:
                    handle.write(data)
                    handle.flush()
                    assert lib.car_performance_read(handle.fileno(), hash32(car.lower()),
                                                   hash32(donor.lower()), ct.byref(result)) == 0, car
                result.source = 1
                return result
            record = read(output)
            assert record.version == 4
            hook.probe_bind(ct.byref(record))
            vehicle = source.linked_key('pvehicle', ps_attrib.pvehicle_key(source, car), 'vehicle')
            idle, maximum = (struct.unpack('<f', source.raw('vehicle', vehicle, n))[0]
                             for n in ('IDLE', 'MAX_RPM'))
            old = layout(mw, 'engine', ref(mw, hash32(donor.lower()), 'engine', '<'), 0x60)
            engine = ct.create_string_buffer(old)
            lib.car_performance_layout(ct.byref(record), 0, False, old, old, engine)
            nine = struct.unpack_from('<9f', engine.raw, 8)
            reference = reference_torque(source, vehicle, idle, maximum,
                                         [idle + (maximum - idle) * i / 8 for i in range(9)])
            sample_worst = max(sample_worst, *(abs(a-b) for a,b in zip(nine, reference)))
            samples += 9
            # Prime denominator excludes every sample and covers the full RPM range.
            rpms = [ct.c_float(idle + (maximum-idle)*i/257).value for i in range(1, 257)]
            for rpm, expected in zip(rpms, reference_torque(source, vehicle, idle, maximum, rpms)):
                actual = ct.c_float()
                assert lib.car_performance_torque(ct.byref(record), engine, rpm, ct.byref(actual)) == 1
                hooked = hook.probe_torque(engine, rpm, 0)
                modified = hook.probe_torque(engine, rpm, 1)
                assert hooked == modified == actual.value
                position = (rpm-idle)/(maximum-idle)*8
                left = min(int(position), 7)
                linear = nine[left] + (nine[left+1]-nine[left])*(position-left)
                observed = linear if linear_control else hooked
                worst = max(worst, (abs(observed-expected), car, rpm))
                broken_worst = max(broken_worst, (abs(linear-expected), car, rpm))
                points += 1
            # A uniform kit gain must survive between knots and through a
            # modified instance; the idle/max envelope can move with the kit.
            kit = bytearray(engine.raw[:0x60])
            struct.pack_into('<9f', kit, 8, *(v+16 for v in nine))
            struct.pack_into('<f', kit, 0x54, maximum*2)
            struct.pack_into('<f', kit, 0x5c, idle*2)
            for rpm, expected in zip(rpms, reference_torque(source, vehicle, idle, maximum, rpms)):
                assert abs(hook.probe_torque(bytes(kit), rpm*2, 1)-(expected+16)) <= 0.0001
            assert hook.probe_torque(engine, idle, 3) == -123.25  # Unbound retail layout.
            hook.probe_release(1)
            assert hook.probe_torque(engine, idle, 0) == -123.25
            assert abs(hook.probe_torque(engine, idle, 2)-nine[0]) <= 0.0001
            hook.probe_release(2)
            assert hook.probe_torque(engine, idle, 2) == -123.25
            legacy = bytearray(output[:312])
            struct.pack_into('<4sI', legacy, 0, b'CPF1', 312)
            legacy_record = read(legacy)
            assert not legacy_record.torque_count
            hook.probe_bind(ct.byref(legacy_record))
            assert hook.probe_torque(engine, idle, 0) == -123.25
            refused = malformed_splines(lib, work, output, car, donor)
            actual_sidecars = ps_attrib.sidecars(source_bytes, donor_bytes, car, donor)
            actual_record = read(actual_sidecars['PERFORMANCE.BIN'])
            if car == 'DBR9':
                check_road_speed_limiter(ecu, lib, actual_record, mw, car, donor,
                                         source.raw('vehicle', vehicle, 'SPEED_LIMITER'))
            matched, _ = native_inputs(lib, source, mw, row, actual_record, True,
                                      verify_kits=car not in siblings)
            if matched:
                production.append(car)
            if car in siblings:
                assert actual_sidecars['PERFORMANCE.BIN'] == car_performance.sibling_record(
                    mw, car, donor, wheels=actual_sidecars['WHEELFIT.BIN']), car
                assert actual_record.version == 3 and not actual_record.torque_count
                overridden.append(car)
            else:
                assert actual_sidecars['PERFORMANCE.BIN'] == output, car
            os.environ['NFS_ADDCAR_PERFORMANCE'] = 'off'
            assert not lib.car_performance_enabled()
            source_match, donor_match = native_inputs(lib, source, mw, row, record, False)
            if donor_match and not source_match:
                off.append(car)
            del os.environ['NFS_ADDCAR_PERFORMANCE']
            assert lib.car_performance_enabled()
            record.source = int(bool(record.version))
            source_match, _ = native_inputs(lib, source, mw, row, record, bool(record.version))
            assert source_match, car
            on.append(car)
        print(f'ProStreet inputs: {len(on)}/31 plain source matches, '
              f'{len(production)}/31 production source matches, {len(off)}/31 Off donor matches; '
              f'{len(overridden)}/10 sibling overrides pinned')
        print(f'Wire: {refused} malformed spline cases/car refused; 31 legacy fallbacks and vault lifetimes passed')
        print(f'Torque: {samples} samples max {sample_worst:.9f} lb-ft; '
              f'{points} off-grid max {worst[0]:.9f} lb-ft ({worst[1]} @ {worst[2]:.3f} RPM); '
              f'broken linear {broken_worst[0]:.5f} lb-ft ({broken_worst[1]} @ {broken_worst[2]:.3f} RPM)')
        assert set(overridden) == siblings and set(production) == {r['origin']['folder'] for r in rows} - siblings
        assert len(on) == len(off) == 31 and samples == 279 and sample_worst <= 0.0001
        assert points == 7936 and worst[0] <= 0.0001
        assert abs(broken_worst[0]-37.04590) < 0.0001 and broken_worst[1] == 'DBR9'
        assert abs(broken_worst[2]-2088.716) < 0.001
        return 0


if __name__ == '__main__':
    raise SystemExit(main())
