"""Offline adaptation of the ProStreet PC shift export with its source slots."""

import hashlib
import struct

from . import car_audio_abi as abi, car_audio_codec as codec, car_audio_x360 as x360
from .car_convert import require


def _inspect(data, sounds):
    count, = struct.unpack_from('<H', data, 10)
    table, bank = struct.unpack_from('<2I', data, 0x1c)
    return abi.inspect_bank(data, dict(
        kind='abk', size=len(data), sha256=hashlib.sha256(data).hexdigest(),
        module_count=count, module_region_offset=table, module_region_size=bank - table,
        module_region_sha256=hashlib.sha256(data[table:bank]).hexdigest(), sounds=sounds))


def translate(data):
    """Return a single-export program and ABI report with original sample metadata.

    Selector indices and report sounds are indexed by the original S10A slots.
    The program holds an empty S10A table and the report keeps the source rates.
    """
    decoded = codec.parse_bank(data)
    bank, = struct.unpack_from('<I', data, 0x20)
    sounds = [dict(empty=True) if sound is None else dict(
        empty=False, offset=sound.header_offset - bank, frames=sound.frames,
        rate=sound.rate, loop_start=sound.loop_start) for sound in decoded]

    interface = 'FX_SHIFTING_01'
    program, _ = x360.translate_undercover(data, {'sounds': sounds}, interface)
    report = _inspect(program, sounds)
    source = _inspect(data, sounds)
    export_sites = {ref['site'] for ref in source['interfaces']
                    if ref['name'] == interface and ref['classification'] == abi.DIRECT}
    source_entry, = (m['entry'] for m in source['modules'] if m['descriptor'] + 4 in export_sites)
    module, = report['modules']
    for call in report['imports']:
        source_site = call['site'] + source_entry - module['entry']
        require(call['classification'] != abi.UNSUPPORTED,
                f'ProStreet shift unresolved import ordinal {call["ordinal"]} '
                f'at source call {source_site - 1:#x}')
        call['source_site'] = source_site
    require(all(player['classification'] == abi.TRANSLATED for player in module['players']),
            'ProStreet shift unsupported player profile')
    report['sounds'] = sounds
    return program, report
