"""Undercover PC stock car tuning projected onto MW performance layouts."""

from bisect import bisect_right
import math
import struct

from . import car_performance
from .car_convert import FitAttributes, hash32, read_vpak, require, span, u32, words


TUNING = 'car_tuning'
INCH, GRAVITY = 0.0254, 9.81
BODY_HEIGHT, BODY_PITCH = 0x5B85FACC, 0xE95257C2  # ecar: drawn body offset, inches and degrees
STOCK_ALIASES = {'LAM_GAL_SUP_08': 'LAM_GAL_560_09'}
DONOR_FIELDS = frozenset(('HandlingRating', 'TORQUE_CONVERTER', 'VACUUM', 0xCF11AF87,
                          'PSI', 'AERO_COEFFICIENT', 'BRAKE_LOCK'))


def vaults(data):
    """Normalize the extra zero dword at the end of the relocation table."""
    for name, binary, vault in read_vpak(data):
        pos = 0
        while pos < len(vault):
            tag, size = words(vault, pos, '<4sI')
            if size == 0:
                break
            require(8 <= size <= len(vault) - pos, 'UC PC vault chunk extent')
            if tag == b'NrtP' and pos + size == len(vault) and (size - 8) % 12 == 4:
                require(not any(vault[-4:]), 'UC PC pointer table padding')
                vault = vault[:pos + 4] + struct.pack('<I', size - 4) + vault[pos + 8:-4]
                break
            pos += size
        yield name, binary, vault


def stock_key(attrib, car):
    own = hash32(STOCK_ALIASES.get(car.upper(), car).lower())
    return attrib.linked_key('pvehicle', own, TUNING)


def curve(attrib, key, field, count=1):
    """Read relocated normalized cubic splines from a tuning collection."""
    vault, dep, pos, size, capacity, flags = attrib.field_site(TUNING, key, field)
    require((size, capacity, flags) == (48 * count, 1, 38), f'Undercover spline schema: {field}')
    out = []
    for at in range(pos, pos + size, 48):
        raw = span(vault.buffers[dep], at, 48, 'Undercover spline header')
        bounds = struct.unpack_from('<4f', raw)
        x_min, x_max, y_min, y_max = bounds
        counts = struct.unpack_from('<6I', raw, 20)[1::2]
        length = counts[0]
        require(counts == (length, length, length) and 2 <= length <= 64 and
                all(math.isfinite(v) for v in bounds) and x_min < x_max and y_min <= y_max,
                f'Undercover spline bounds: {field}')
        vectors = []
        for offset in (20, 28, 36):
            target = vault.pointer(dep, at + offset)
            require(target is not None, f'Undercover spline relocation: {field}')
            sec, loc = target
            values = words(vault.buffers[sec], loc, f'<{length}f')
            require(all(math.isfinite(v) for v in values), f'Undercover spline vector: {field}')
            vectors.append(values)
        xs = vectors[0]
        require(0 <= xs[0] < xs[-1] <= 1 and all(a < b for a, b in zip(xs, xs[1:])),
                f'Undercover spline knots: {field}')
        out.append((bounds, *vectors))
    return out


def evaluate(spline, value, *, torque=False):
    (x_min, x_max, y_min, y_max), xs, ys, second = spline
    x = min(1.0, max(0.0, (value - x_min) / (x_max - x_min)))
    hi = max(1, min(bisect_right(xs, x), len(xs) - 1))
    lo = hi - 1
    width = xs[hi] - xs[lo]
    b = (x - xs[lo]) / width
    a = 1.0 - b
    y = (a * ys[lo] + b * ys[hi] +
         ((a**3 - a) * second[lo] + (b**3 - b) * second[hi]) * width**2 / 6)
    result = y_min + (y_max - y_min) * y
    if torque:
        if 0 < x_min and value < x_min:
            return result * value / x_min
        if value > x_max:
            return y_min + (y_max - y_min) * ys[-1]
    return result if torque else min(y_max, max(y_min, result))


def compression(load, stiffness, progression, travel):
    """Resting spring compression in metres; both games solve k*c*(1 + p*c) = load (stiffness lb/in, travel in)."""
    k = stiffness * 175.1268
    return min((math.sqrt(1 + 4 * progression * load / k) - 1) / (2 * progression), travel * INCH)


def mass(source, native, car):
    """The weight this car has in MW: its performance record's own rule."""
    if car in car_performance.SIBLINGS:
        sibling, _, weight = car_performance.SIBLINGS[car][:3]
        return native.floats('pvehicle', hash32(sibling.lower()), ('MASS',))[0] * weight
    return source.floats(TUNING, stock_key(source, car), ('MASS',))[0]


def stance(source, native, car, donor, box_lift):
    """MW RIDE_HEIGHT (front, rear) that rests the body where Undercover draws it.

    RIDE_HEIGHT is the unloaded height in inches in both games, but Undercover's springs are about ten times
    softer (with ten times the progression) and its renderer moves the body by a per-car ecar height and pitch
    before drawing. The sum is the visible stance; MW then needs its own springs' compression added back.
    box_lift: Undercover's collision box half height minus the converted one's (MW hangs the wheels on it).
    """
    own = stock_key(source, car)

    def axles(attrib, cls, key, load):
        rows = [attrib.floats(cls, key, (name,)) for name in
                ('RIDE_HEIGHT', 'SPRING_STIFFNESS', 'SPRING_PROGRESSION', 'TRAVEL')]
        return [(row[0], compression(load, *row[1:])) for row in zip(*rows)]

    def get(name):
        return source.floats(TUNING, own, (name,))[0]

    ecar = hash32(car.lower())
    height, = source.floats('ecar', ecar, (BODY_HEIGHT,))
    pitch, = source.floats('ecar', ecar, (BODY_PITCH,))
    front = get('FRONT_AXLE')
    uc = axles(source, TUNING, own, get('MASS') * GRAVITY / 4)
    mw = axles(native, 'chassis', native.linked_key('pvehicle', hash32(donor.lower()), 'chassis'),
               mass(source, native, car) * GRAVITY / 4)
    out = []
    for x, (ride, sag), (_, native_sag) in zip((front, front - get('WHEEL_BASE')), uc, mw):
        body = (ride + height) * INCH - sag - x * math.sin(math.radians(pitch))  # positive pitch is nose down
        out.append((body + box_lift + native_sag) / INCH)
    return tuple(out)


def wheel_fit(attributes, donor_data, car, donor, *, box_lift):
    from . import car_convert as mw
    base = mw.wheel_sidecar(attributes, car, donor, vaults=vaults(attributes))
    # No stock pvehicle for the Superleggera. Its own ecar differs from the
    # LP560-4, so the performance alias cannot establish its tyre dimensions.
    if car in STOCK_ALIASES:
        return base
    source, native = FitAttributes(attributes, vaults=vaults(attributes)), FitAttributes(donor_data)
    ride = stance(source, native, car, donor, box_lift)
    # Travel stays with the MW springs it was authored for.
    travel = native.floats('chassis', native.linked_key('pvehicle', hash32(donor.lower()), 'chassis'), ('TRAVEL',))
    dimensions = ride + travel + source.floats(
        TUNING, stock_key(source, car), ('TRACK_WIDTH', 'WHEEL_BASE', 'FRONT_AXLE') + mw.TIRE_FIELDS)
    require(len(dimensions) == 14 and all(math.isfinite(v) and v > 0 for v in dimensions),
            'UC chassis and tyre dimensions')
    # Keep the MW body motion and cameras either side of the physical fit. The
    # donor's drawn height offset corrects the donor's model, not this one.
    tail = mw.render_fit(donor_data, donor)
    return (base[:4] + struct.pack('<I', 2) + base[8:] + bytes(4) + tail[4:48] +
            struct.pack('<14f', *dimensions) + tail[104:])


def performance(attributes, donor_data, car, donor, *, wheels=None):
    if wheels is None and car in car_performance.SIBLINGS:
        wheels = wheel_fit(attributes, donor_data, car, donor, box_lift=0)  # gearing reads its tyres only
    sibling = car_performance.sibling_record(donor_data, car, donor, wheels=wheels)
    if sibling is not None:
        return sibling
    return source_performance(attributes, donor_data, car, donor)


def source_performance(attributes, donor_data, car, donor):
    """Serialize the stock inputs MW can consume. Keep its chassis and kit model."""
    attrib = FitAttributes(attributes, vaults=vaults(attributes))
    native = FitAttributes(donor_data)
    own = stock_key(attrib, car)
    retail = hash32(donor.lower())

    def source(name):
        return attrib.floats(TUNING, own, (name,))

    idle, = source('IDLE')
    maximum, = source('MAX_RPM')
    require(0 < idle < maximum, 'Undercover engine RPM range')
    torque, = curve(attrib, own, 'TORQUE')
    brakes = curve(attrib, own, 'BRAKES', 2)
    steering, = curve(attrib, own, 'STEERING')
    handbrake, = curve(attrib, own, 'EBRAKE')
    onset, cutoff = source('SPEED_LIMITER')
    require(0 < onset < cutoff, 'Undercover limiter thresholds')
    overrides = {
        'TORQUE': tuple(evaluate(torque, idle + (maximum - idle) * i / 8, torque=True)
                        for i in range(9)),
        'SPEED_LIMITER': (onset, cutoff - onset),
        # Undercover initializes the static brake torques at zero mph. MW
        # expects torque before its service and handbrake multipliers.
        'BRAKES': tuple(evaluate(spline, 0) / 4 for spline in brakes),
        'EBRAKE': (evaluate(handbrake, 0) / 10,),
        'STEERING': (evaluate(steering, 0),),
    }
    records = []
    for cls, fields in (('pvehicle', car_performance.VEHICLE), *car_performance.LINKS[:-1]):
        donor_key = retail if cls == 'pvehicle' else native.linked_key('pvehicle', retail, cls)
        values = []
        for name, _, _, capacity, _ in fields:
            if name in overrides:
                value = overrides[name]
            elif name in DONOR_FIELDS:
                value = native.floats(cls, donor_key, (name,))
            else:
                value = source(name)
                if name == 'GEAR_RATIO':
                    value = value[:capacity]  # MW has seven forward slots.
                elif name == 0x5250EB92:
                    value = value[:capacity] + native.floats(cls, donor_key, (name,))[len(value):capacity]
            require((3 <= len(value) <= capacity if name == 'GEAR_RATIO' else len(value) == capacity) and
                    all(math.isfinite(v) and abs(v) <= 100000 for v in value),
                    f'Undercover performance field: {cls}.{name}')
            values.append(value)
        records.append(values)
    stock = car_performance.serialize(records, car, donor, torque_spline=torque)
    # CPF5 appends the two axle splines to the CPF4 engine record.
    extension = b''
    for bounds, xs, ys, second in brakes:
        require(0 <= bounds[2] <= bounds[3] <= 400000 and
                evaluate((bounds, xs, ys, second), 0) > 0, 'Undercover brake torque range')
        extension += struct.pack(f'<4fI{3 * len(xs)}f', *bounds, len(xs), *xs, *ys, *second)
    return struct.pack('<4sI', b'CPF5', len(stock) + len(extension)) + stock[8:] + extension
