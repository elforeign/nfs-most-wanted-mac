#include "game_select.h"
// A descriptor catalogue for known scene passes and a history of those met on demand, replayed after shader readiness.
#include "pipeline_cache.h"
#include "render_gbuffer.h"
#include "blackbox_errors.h"
#include "d3d9_internal.h"
#if NFS_GAME == NFS_GAME_MW
#define HEADLIGHTS_CORE_ONLY
#include "headlights.h"
#include "rain_cover.h"
#include "realworld_materials.h"
#include "roadfilm.h"
#include "settings.h"
extern int float_scene_on;
#endif
#include <pthread.h>
#include <unistd.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

typedef struct { uint32_t format, offset, buffer; } PipelineAttribute;
typedef struct { uint32_t stride, step, rate; } PipelineLayout;
typedef struct {
    uint64_t vertex, fragment;
    uint32_t samples, a2c, color, depth, stencil;
    uint32_t blend, mask, srcRGB, dstRGB, opRGB, srcAlpha, dstAlpha, opAlpha;
    PipelineAttribute attributes[31];
    PipelineLayout layouts[31];
    uint32_t gbuffer; // export mode, zero for a single-target recipe
} PipelineRecipe;
_Static_assert(sizeof(PipelineRecipe)==816, "recipe identity must have no implicit padding");

// Observed race, pursuit and front-end to free-roam descriptors: shader identities and API state only.
// samples=0 follows the configured scene AA; samples=1 identifies a single-sample pass.
#if NFS_GAME == NFS_GAME_MW
static const PipelineRecipe recipes[] = {
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=15,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x3DB3EADEE293CEC0ull,.fragment=0xAC2DFFD88DB7282Eull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=8,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x10EC14D8F769FFF2ull,.fragment=0x6926EBA765BD123Aull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=0,.mask=15,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,16,0},[2]={29,24,0},[3]={29,32,0},[4]={29,40,0},},.layouts={[0]={48,1,1},}}, // draw
    {.vertex=0x10EC14D8F769FFF2ull,.fragment=0xECA21B0A3ABE0E50ull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=0,.mask=15,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,16,0},[2]={29,24,0},[3]={29,32,0},[4]={29,40,0},},.layouts={[0]={48,1,1},}}, // draw
    {.vertex=0x10EC14D8F769FFF2ull,.fragment=0x1216F54625AD74A3ull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=0,.mask=15,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,16,0},[2]={29,24,0},[3]={29,32,0},[4]={29,40,0},},.layouts={[0]={48,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x79095094E9DB4CD9ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x276CD94301517EABull,.fragment=0x5EB25C30C21555B5ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x79095094E9DB4CD9ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x276CD94301517EABull,.fragment=0x5EB25C30C21555B5ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xFC40D79EA2195B93ull,.fragment=0xAC200C82792EE467ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=8,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xFC40D79EA2195B93ull,.fragment=0xAC200C82792EE467ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=8,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // ao
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // ao
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xD23D672E82035832ull,.fragment=0x12C36106BE70F51Cull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xCD4F73B949AEBF49ull,.fragment=0xE35BED5E66F8B15Cull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x41E307FC0865E15Aull,.fragment=0xDC737DE47EE47CE6ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // material
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // material
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=14,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao_material
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x17CBDEEB355864FEull,.fragment=0xADE81D735C0E07Full,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0xA8E607594F21B395ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x17CBDEEB355864FEull,.fragment=0x6C2BFCC28133F85Eull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0x63945F44A614DA61ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // ao
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x9F5F744034EFE50Dull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF8BA847D12151E05ull,.fragment=0xDC87CFDFD800390Dull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF8BA847D12151E05ull,.fragment=0xDC87CFDFD800390Dull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // ao
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0x831FF309826D8129ull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=15,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=1,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC9C9F2C04A3D9198ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // ao
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // ao
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x41E307FC0865E15Aull,.fragment=0xDC737DE47EE47CE6ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0xF8BA847D12151E05ull,.fragment=0xDC87CFDFD800390Dull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF8BA847D12151E05ull,.fragment=0xDC87CFDFD800390Dull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0x831FF309826D8129ull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=0,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x79095094E9DB4CD9ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x79095094E9DB4CD9ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xAD48AC75000CD218ull,.fragment=0xC2379A4BFC53380Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={29,24,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0xAD48AC75000CD218ull,.fragment=0xC2379A4BFC53380Cull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={29,24,0},},.layouts={[0]={32,1,1},}}, // ao
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xC73474161E8B19C6ull,.fragment=0x2C1F5EBBE35EE526ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF72413A29F02BF0Cull,.fragment=0x97F8793DFF33706Cull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0xC73474161E8B19C6ull,.fragment=0x2C1F5EBBE35EE526ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF72413A29F02BF0Cull,.fragment=0x97F8793DFF33706Cull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE0993A6CB2DF28B3ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0x3518435C700AC37Dull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE0993A6CB2DF28B3ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0x3518435C700AC37Dull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0x831FF309826D8129ull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=15,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=1,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC9C9F2C04A3D9198ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // ao
    {.vertex=0xCD4F73B949AEBF49ull,.fragment=0xE35BED5E66F8B15Cull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xD1D251012267C742ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE37C3C0C643B3765ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0xD516279E56D3CE4Full,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x79095094E9DB4CD9ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=0,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x79095094E9DB4CD9ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=0,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x1CA10513B3B3ABB7ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x79095094E9DB4CD9ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=8,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    // Additional descriptors observed with scene AA off; AO retains its own 4x target.
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0xFF2B33CA5DF2B289ull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=15,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=1,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xAD48AC75000CD218ull,.fragment=0xC2379A4BFC53380Cull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={29,24,0},},.layouts={[0]={32,1,1},}}, // ao
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x1CA10513B3B3ABB7ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC9C9F2C04A3D9198ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // ao
    {.vertex=0x95B906B41D33AEFCull,.fragment=0x212BB74702976232ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0xA00BA3C726C0F703ull,.fragment=0xDC9FF4089EF80272ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0x19BC3719E8FCC599ull,.fragment=0x14A736A8C401260Full,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // ao
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // ao
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xD23D672E82035832ull,.fragment=0x12C36106BE70F51Cull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xCD4F73B949AEBF49ull,.fragment=0xE35BED5E66F8B15Cull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // material
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // material
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=14,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao_material
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x17CBDEEB355864FEull,.fragment=0xADE81D735C0E07Full,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0xA8E607594F21B395ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x17CBDEEB355864FEull,.fragment=0x6C2BFCC28133F85Eull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0x63945F44A614DA61ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // ao
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x9F5F744034EFE50Dull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF8BA847D12151E05ull,.fragment=0xDC87CFDFD800390Dull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0x70CAEBFE51D092B2ull,.fragment=0x890694C4F920F92Aull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x70CAEBFE51D092B2ull,.fragment=0x890694C4F920F92Aull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0xFF2B33CA5DF2B289ull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=0,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // ao
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC9C9F2C04A3D9198ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // ao
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // ao
    // Scene-AA, reflection and AO variants observed during a fresh-profile free roam.
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x9F5F744034EFE50Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF8BA847D12151E05ull,.fragment=0xDC87CFDFD800390Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x70CAEBFE51D092B2ull,.fragment=0x890694C4F920F92Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0x63945F44A614DA61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xCD4F73B949AEBF49ull,.fragment=0xE35BED5E66F8B15Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xD1D251012267C742ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={12,1,1},}}, // draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0xD23D672E82035832ull,.fragment=0x12C36106BE70F51Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xCD4F73B949AEBF49ull,.fragment=0xE35BED5E66F8B15Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x41E307FC0865E15Aull,.fragment=0xDC737DE47EE47CE6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // material
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // material
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x17CBDEEB355864FEull,.fragment=0xADE81D735C0E07Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0xA8E607594F21B395ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xC73474161E8B19C6ull,.fragment=0x2C1F5EBBE35EE526ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF72413A29F02BF0Cull,.fragment=0x97F8793DFF33706Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0x17CBDEEB355864FEull,.fragment=0x6C2BFCC28133F85Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE0993A6CB2DF28B3ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0x3518435C700AC37Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},}}, // draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x1CA10513B3B3ABB7ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0xF8BA847D12151E05ull,.fragment=0xDC87CFDFD800390Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xC73474161E8B19C6ull,.fragment=0x2C1F5EBBE35EE526ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF72413A29F02BF0Cull,.fragment=0x97F8793DFF33706Cull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0xA00BA3C726C0F703ull,.fragment=0xDC9FF4089EF80272ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x41E307FC0865E15Aull,.fragment=0xDC737DE47EE47CE6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // ao
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x41E307FC0865E15Aull,.fragment=0xDC737DE47EE47CE6ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0x19BC3719E8FCC599ull,.fragment=0x14A736A8C401260Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE0993A6CB2DF28B3ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0x3518435C700AC37Dull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}}, // material
    {.vertex=0x276CD94301517EABull,.fragment=0xE8F396F8900459D5ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x3A6125718051C2ECull,.fragment=0xDB84483DFA261F46ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // water
    {.vertex=0x19BC3719E8FCC599ull,.fragment=0xC9C8CC8F2473EF9Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0xC655E007CC06A5EEull,.fragment=0x8C555D73AE45DB3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // water
    {.vertex=0xC655E007CC06A5EEull,.fragment=0xD0C45354F6452EECull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // water
    {.vertex=0x95B906B41D33AEFCull,.fragment=0x212BB74702976232ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0xBC2295905401BE88ull,.fragment=0x3033D0B045376945ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0xBC2295905401BE88ull,.fragment=0xF2D2B2F4E7AB7E8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // aux
    {.vertex=0xFC40D79EA2195B93ull,.fragment=0xAC200C82792EE467ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    // Additional first-race draw variants.
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC9C9F2C04A3D9198ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0x10EC14D8F769FFF2ull,.fragment=0x8E3B2CD581478AD2ull,.samples=0,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=0,.mask=15,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,16,0},[2]={29,24,0},[3]={29,32,0},[4]={29,40,0},},.layouts={[0]={48,1,1},}}, // draw
    {.vertex=0xA496B86101949ADull,.fragment=0xB32916C32227B16Full,.samples=0,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC9C9F2C04A3D9198ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x4DDD91C1FDECF8A2ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xD1D251012267C742ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}}, // draw
    // First-race material/headlight, reflection and shadow descriptor combinations.
    {.vertex=0x4303D4718533FB45ull,.fragment=0xA8117D233D987B61ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x43073A718536DE6Eull,.fragment=0xE42A5D3DFF0B3AC8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x6DCA519442107052ull,.fragment=0x8849C6ECC21C1362ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x6DCA519442107052ull,.fragment=0xD00FED10E79CDE4Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0x8627519DF2701F1ull,.fragment=0x63945F44A614DA61ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x8627519DF2701F1ull,.fragment=0xA8E607594F21B395ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x865DB19DF29E51Aull,.fragment=0x25F6C6A8CDCE403Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x865DB19DF29E51Aull,.fragment=0xDB185C8F2E4109C8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x102FE4DEE25A72E6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x48546EDC15B09A40ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB007512EC88CFEC4ull,.fragment=0x18D415C19A50B74Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xB00AB72EC88FE1EDull,.fragment=0x18D77BC19A539A77ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xB0C0440EFE3C0BD4ull,.fragment=0xC8FBECD5A58C724Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB0C0440EFE3C0BD4ull,.fragment=0xC8FBECD5A58C724Cull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB0C0440EFE3C0BD4ull,.fragment=0xC8FBECD5A58C724Cull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB0C0440EFE3C0BD4ull,.fragment=0xC8FBECD5A58C724Cull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB15B33C7308E1130ull,.fragment=0xCB506408952AE845ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xB68CF86241B03D45ull,.fragment=0x102FE4DEE25A72E6ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB68CF86241B03D45ull,.fragment=0x48546EDC15B09A40ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB6905E6241B3206Eull,.fragment=0x10334ADEE25D560Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB6905E6241B3206Eull,.fragment=0x4857D4DC15B37D69ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xCEFBF507D0EBC170ull,.fragment=0x94FB7273B32AF6BCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xCEFBF507D0EBC170ull,.fragment=0xD96A6854FB2A4A6Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xCF062707D0F46AEBull,.fragment=0x2603CBF617A84215ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xCF062707D0F46AEBull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xD670E00AFF5B0E50ull,.fragment=0x1690052AD326875Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xD670E00AFF5B0E50ull,.fragment=0x297B75A9F9D407B0ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xD674460AFF5DF179ull,.fragment=0x168C9F2AD323A434ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xD674460AFF5DF179ull,.fragment=0x297EDBA9F9D6EAD9ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xD67B120AFF63B7CBull,.fragment=0x168C9F2AD323A434ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xD67B120AFF63B7CBull,.fragment=0x297EDBA9F9D6EAD9ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0xF0E03BDCF8F9A06Eull,.fragment=0x91BE4A3A04A06E6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF0E03BDCF8F9A06Eull,.fragment=0x91BE4A3A04A06E6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF0E03BDCF8F9A06Eull,.fragment=0x91BE4A3A04A06E6ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF0E03BDCF8F9A06Eull,.fragment=0x91BE4A3A04A06E6ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF0E03BDCF8F9A06Eull,.fragment=0x91BE4A3A04A06E6ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xF0E3A1DCF8FC8397ull,.fragment=0x91F4AA3A04CEA0Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB0C0440EFE3C0BD4ull,.fragment=0xC8FBECD5A58C724Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    {.vertex=0xB16565C73096BAABull,.fragment=0xE35BED5E66F8B15Cull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}}, // draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}}, // draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
    // Pursuit particle draw met 49 s into a night pursuit.
    {.vertex=0xFC40D79EA2195B93ull,.fragment=0xAC200C82792EE467ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=0,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},},.layouts={[0]={36,1,1},}}, // draw
};
// Night-beam descriptors from the main scene and its lamp depth passes.
static const PipelineRecipe beam_recipes[] = {
    {.vertex=0x475D6C4017CE0066ull,.fragment=0x82B69DB5625202B2ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xAA953CF3B71B069Dull,.fragment=0x4525B2DC2D99A229ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x475A064017CB1D3Dull,.fragment=0x170C8363454B21FBull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x8FF20D50C918CEB8ull,.fragment=0xDFB9DA529DC1E132ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x8FF20D50C918CEB8ull,.fragment=0xDFB9DA529DC1E132ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x41E66DFC0868C483ull,.fragment=0xDC76E3E47EE7600Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}},
    {.vertex=0x5FD6489A4DB7E44Full,.fragment=0xAAAE35ADE895AFull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xF72779A29F05A235ull,.fragment=0x97FBDF3DFF365395ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}},
    {.vertex=0x5FCC169A4DAF3AD4ull,.fragment=0x2C1F5EBBE35EE526ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xDB0441F77A8A0063ull,.fragment=0xE0993A6CB2DF28B3ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xDAFA0FF77A8156E8ull,.fragment=0xCC660E64C1559E3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x43A8DEEF29339902ull,.fragment=0x3514DD5C7007E054ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}},
    {.vertex=0xAA953CF3B71B069Dull,.fragment=0x4525B2DC2D99A229ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x41E66DFC0868C483ull,.fragment=0xDC76E3E47EE7600Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}},
    {.vertex=0xB011832EC895A83Full,.fragment=0x18D77BC19A539A77ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
};
// Translated world/normal-map shader pairs for the 36-byte opaque and
// 60-byte transition declarations. Each pair expands to its observed shells.
static const struct {
    uint64_t vertex, fragment;
    unsigned first, count, stride;
} grass_beam_pairs[] = {
    {0x97049AED6CCB4FA7ull, 0xA8117D233D987B61ull, 1, 1, 36},
    {0xCD4F73B949AEBF49ull, 0xE35BED5E66F8B15Cull, 6, 1, 60},
    {0x178AC465012A8B89ull, 0x2603CBF617A84215ull, 1, 5, 36},
    {0xE7C433EDE57DF193ull, 0xA8E607594F21B395ull, 6, 1, 60},
    {0xE7C433EDE57DF193ull, 0x63945F44A614DA61ull, 6, 5, 60},
    {0x178AC465012A8B89ull, 0x2831A1E4BCEDFBA7ull, 1, 5, 36},
};
// Busted sequence (arrest scene and the screens after it): the same descriptors
// with two arrest scenes, at noon and at midnight, on two free-roam routes.
static const PipelineRecipe arrest_recipes[] = {
    {.vertex=0x10EC14D8F769FFF2ull,.fragment=0x8E3B2CD581478AD2ull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=0,.mask=15,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,16,0},[2]={29,24,0},[3]={29,32,0},[4]={29,40,0},},.layouts={[0]={48,1,1},}},
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=0,.mask=15,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}},
    {.vertex=0xCEE25CC8AE068989ull,.fragment=0x15BACEEF7820C1FAull,.samples=0,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0xCEE25CC8AE068989ull,.fragment=0x15BACEEF7820C1FAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xCEE25CC8AE068989ull,.fragment=0x15BACEEF7820C1FAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},},.gbuffer=3},
    {.vertex=0xCEE25CC8AE068989ull,.fragment=0x15BACEEF7820C1FAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xCEE25CC8AE068989ull,.fragment=0x15BACEEF7820C1FAull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0xCEE25CC8AE068989ull,.fragment=0x15BACEEF7820C1FAull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0xEE66A656392F3DD5ull,.fragment=0x978FD294E2A5BB5Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xEE66A656392F3DD5ull,.fragment=0x978FD294E2A5BB5Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},},.gbuffer=3},
    {.vertex=0xEE66A656392F3DD5ull,.fragment=0x978FD294E2A5BB5Eull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={30,36,0},[5]={30,48,0},},.layouts={[0]={60,1,1},}},
};
// Race passes with additional blend, vertex layout and side-buffer states.
static const PipelineRecipe race_state_recipes[] = {
    {.vertex=0xCD4F73B949AEBF49ull,.fragment=0xE35BED5E66F8B15Cull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0xA70F62B427068F7Bull,.fragment=0xFDC2746F8CA4805ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xCD78F1905DD49F07ull,.fragment=0x1EDD74B03B6488C6ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xCD78F1905DD49F07ull,.fragment=0x2083872F584D9867ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE37C3C0C643B3765ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0xD516279E56D3CE4Full,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}},
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC6E6F12098E182E6ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}},
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x125774CBCDABC297ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0x6361FE63911F9F8Bull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=15,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=1,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}},
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x125774CBCDABC297ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x125774CBCDABC297ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0xF0E03BDCF8F9A06Eull,.fragment=0x91BE4A3A04A06E6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0xCD78F1905DD49F07ull,.fragment=0x1EDD74B03B6488C6ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xCD78F1905DD49F07ull,.fragment=0x2083872F584D9867ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    // Later race draws.
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=0,.dstRGB=3,.opRGB=0,.srcAlpha=0,.dstAlpha=3,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=1},
    {.vertex=0xAD48AC75000CD218ull,.fragment=0xC2379A4BFC53380Cull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={29,24,0},},.layouts={[0]={32,1,1},}},
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0xAA98A2F3B71DE9C6ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC9C9F2C04A3D9198ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=1},
    {.vertex=0xA70F62B427068F7Bull,.fragment=0xFDC2746F8CA4805ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3},
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE0993A6CB2DF28B3ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0x3518435C700AC37Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}},
    {.vertex=0xC73474161E8B19C6ull,.fragment=0x2C1F5EBBE35EE526ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xF72413A29F02BF0Cull,.fragment=0x97F8793DFF33706Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},}},
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0x6361FE63911F9F8Bull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=0,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}},
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0x6361FE63911F9F8Bull,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=15,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=1,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}},
    {.vertex=0x4F7FA17E9A753F92ull,.fragment=0xC6E6F12098E182E6ull,.samples=4,.a2c=0,.color=10,.depth=250,.stencil=0,.blend=1,.mask=15,.srcRGB=0,.dstRGB=0,.opRGB=0,.srcAlpha=0,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},}},
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=115,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=1},
    {.vertex=0xA496B86101949ADull,.fragment=0xB32916C32227B16Full,.samples=1,.a2c=0,.color=80,.depth=0,.stencil=0,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},}},
    {.vertex=0xD67B120AFF63B7CBull,.fragment=0x87E4E92286BDE4F9ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0xD67B120AFF63B7CBull,.fragment=0xB82691B2463CAA14ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0xDF1BCF8BF5A4EAC5ull,.fragment=0x416837089B371F11ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xDF1BCF8BF5A4EAC5ull,.fragment=0xF9A210E475B65427ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x125774CBCDABC297ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xF0D96FDCF8F3DA1Cull,.fragment=0x91BE4A3A04A06E6ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xCD6EBF905DCBF58Cull,.fragment=0xADE81D735C0E07Full,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0xCD6EBF905DCBF58Cull,.fragment=0x6C2BFCC28133F85Eull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0xCD78F1905DD49F07ull,.fragment=0x1EDD74B03B6488C6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xCD78F1905DD49F07ull,.fragment=0x2083872F584D9867ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1},
    {.vertex=0xCD78F1905DD49F07ull,.fragment=0x1EDD74B03B6488C6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3},
    {.vertex=0xCD78F1905DD49F07ull,.fragment=0x2083872F584D9867ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3},
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0x63945F44A614DA61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0x22188E06B1D64C99ull,.fragment=0x3A5436CD5926B311ull,.samples=1,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0xB011832EC895A83Full,.fragment=0xA77F31C9E6B959B2ull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0x475A064017CB1D3Dull,.fragment=0x170C8363454B21FBull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0xA70530B426FDE600ull,.fragment=0x12C36106BE70F51Cull,.samples=1,.a2c=0,.color=10,.depth=252,.stencil=0,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},}},
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=0,.dstRGB=3,.opRGB=0,.srcAlpha=0,.dstAlpha=3,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=0,.dstRGB=3,.opRGB=0,.srcAlpha=0,.dstAlpha=3,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=0,.dstRGB=3,.opRGB=0,.srcAlpha=0,.dstAlpha=3,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},}},
};
#else
#include "game_pipeline_recipes.h"
#endif
#if NFS_GAME == NFS_GAME_PRIVATE
#include "game_hdr_recipes.h"
#endif
// Protects functions, states and libraries. Readers: descriptor(), cached(),
// pipeline_cached_library(), pipeline_loading_done(); writers also include
// pipeline_register_shader(). Metal compilation never holds this mutex.
static pthread_mutex_t pipeline_cache_mu = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary<NSNumber *, id<MTLFunction>> *functions;
static NSMutableDictionary<NSData *, id<MTLRenderPipelineState>> *states;
static NSMutableSet<id<MTLLibrary>> *libraries;
static int loading = 1;
static pthread_t frame_thread;
static _Thread_local int frame_scope;
static uint64_t frame_builds, frame_ns, known_builds, last_builds, last_known, last_tick;
static uint64_t frame_library_compiles;
static NSUInteger scene_sample_count=1;
#if NFS_GAME == NFS_GAME_MW
static uint32_t scene_aa_samples[4];
static unsigned scene_aa_count;
#endif
static PipelineRecipe resolve_recipe(PipelineRecipe r) {
    if (!r.samples) r.samples=(uint32_t)scene_sample_count;
    return r;
}
static int enabled(void) { const char *s=getenv("NFS_PSO_PREWARM"); return !s || atoi(s); }
int pipeline_prewarm_enabled(void) { return enabled(); }
static id<MTLFunction> (^gbuffer_stage_function)(uint64_t, unsigned);
void pipeline_gbuffer_register(id<MTLFunction> (^stage)(uint64_t, unsigned)) {
    gbuffer_stage_function = [stage copy];
}

void pipeline_frame_scope(int active) { frame_scope=active; }
static int on_frame_path(void) { return diag_on && !__atomic_load_n(&loading,__ATOMIC_ACQUIRE) && (frame_scope || pthread_equal(frame_thread,pthread_self())); }
id<MTLLibrary> pipeline_library_source(NSString *source, const char *pass, NSError **error) {
    if (on_frame_path()) {
        __atomic_add_fetch(&frame_library_compiles,1,__ATOMIC_RELAXED);
        diag_event("pipeline_library_sync: pass=%s",pass);
    }
    // Diagnostic cold-cache proof: a per-process comment changes every source's hash, so Metal's shared
    // compiler cache misses for these libraries as on a first run.
    // Worker threads compile concurrently from the first call on: read the switch once.
    static int cold;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cold=diag_on && getenv("BOOT_DIAG_COLD_LIBRARIES"); });
    if (cold) source=[source stringByAppendingFormat:@"\n// cold %d %llu\n",getpid(),(unsigned long long)host_ticks()];
    uint64_t start=diag_on ? host_ticks() : 0;
    id<MTLLibrary> library=[mtl newLibraryWithSource:source options:nil error:error];
    if (!library) blackbox_error(BB_ERR_SHADER, BB_OP_LIBRARY, error && *error ? (*error).code : 0, 0, 0, 0);
    if (diag_on) diag_event("pipeline_library_ms: pass=%s ms=%.3f frame=%d queue=%s", pass,
        (host_ticks()-start)/1e6, on_frame_path(), dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL));
    return library;
}

void pipeline_register_shader(uint64_t key, id<MTLFunction> function) {
    if (!function) return;
    pthread_mutex_lock(&pipeline_cache_mu);
    if (!functions) functions=[NSMutableDictionary new];
    functions[@(key)]=function;
    pthread_mutex_unlock(&pipeline_cache_mu);
}
static PipelineRecipe describe(MTLRenderPipelineDescriptor *d, uint64_t v, uint64_t f) {
    PipelineRecipe r={0};
    r.vertex=v; r.fragment=f; r.samples=(uint32_t)d.rasterSampleCount; r.a2c=d.alphaToCoverageEnabled;
    r.color=(uint32_t)d.colorAttachments[0].pixelFormat; r.depth=(uint32_t)d.depthAttachmentPixelFormat;
    r.stencil=(uint32_t)d.stencilAttachmentPixelFormat;
    MTLRenderPipelineColorAttachmentDescriptor *c=d.colorAttachments[0];
    r.blend=c.blendingEnabled; r.mask=(uint32_t)c.writeMask;
    r.srcRGB=(uint32_t)c.sourceRGBBlendFactor; r.dstRGB=(uint32_t)c.destinationRGBBlendFactor; r.opRGB=(uint32_t)c.rgbBlendOperation;
    r.srcAlpha=(uint32_t)c.sourceAlphaBlendFactor; r.dstAlpha=(uint32_t)c.destinationAlphaBlendFactor; r.opAlpha=(uint32_t)c.alphaBlendOperation;
    for (int i=0;i<31;++i) {
        MTLVertexAttributeDescriptor *a=d.vertexDescriptor.attributes[i];
        if (a.format) r.attributes[i]=(PipelineAttribute){(uint32_t)a.format,(uint32_t)a.offset,(uint32_t)a.bufferIndex};
        MTLVertexBufferLayoutDescriptor *l=d.vertexDescriptor.layouts[i];
        if (l.stride) r.layouts[i]=(PipelineLayout){(uint32_t)l.stride,(uint32_t)l.stepFunction,(uint32_t)l.stepRate};
    }
    return r;
}
static MTLRenderPipelineDescriptor *descriptor(const PipelineRecipe *r) {
    MTLRenderPipelineDescriptor *d=[MTLRenderPipelineDescriptor new];
    pthread_mutex_lock(&pipeline_cache_mu);
    d.vertexFunction=functions[@(r->vertex)]; d.fragmentFunction=functions[@(r->fragment)];
    pthread_mutex_unlock(&pipeline_cache_mu);
    if (r->gbuffer) {
        if (!gbuffer_stage_function) return nil;
        if (r->gbuffer == GBUFFER_SURFACE)
            d.vertexFunction = gbuffer_stage_function(r->vertex,r->gbuffer);
        if (r->gbuffer >= GBUFFER_INVALIDATE)
            d.fragmentFunction = gbuffer_stage_function(r->fragment,r->gbuffer);
        render_gbuffer_formats(d,r->gbuffer);
    }
    if (!d.vertexFunction || !d.fragmentFunction) return nil;
    d.rasterSampleCount=r->samples; d.alphaToCoverageEnabled=r->a2c;
    d.depthAttachmentPixelFormat=r->depth; d.stencilAttachmentPixelFormat=r->stencil;
    MTLRenderPipelineColorAttachmentDescriptor *c=d.colorAttachments[0];
    c.pixelFormat=r->color; c.blendingEnabled=r->blend; c.writeMask=r->mask;
    c.sourceRGBBlendFactor=r->srcRGB; c.destinationRGBBlendFactor=r->dstRGB; c.rgbBlendOperation=r->opRGB;
    c.sourceAlphaBlendFactor=r->srcAlpha; c.destinationAlphaBlendFactor=r->dstAlpha; c.alphaBlendOperation=r->opAlpha;
    MTLVertexDescriptor *vd=[MTLVertexDescriptor vertexDescriptor];
    for (int i=0;i<31;++i) {
        if (r->attributes[i].format) {
            vd.attributes[i].format=r->attributes[i].format; vd.attributes[i].offset=r->attributes[i].offset;
            vd.attributes[i].bufferIndex=r->attributes[i].buffer;
        }
        if (r->layouts[i].stride) {
            vd.layouts[i].stride=r->layouts[i].stride; vd.layouts[i].stepFunction=r->layouts[i].step; vd.layouts[i].stepRate=r->layouts[i].rate;
        }
    }
    d.vertexDescriptor=vd;
    return d;
}
#include "pipeline_history.h"
static void record(const PipelineRecipe *r, const char *pass) {
    char text[4096]; int n=snprintf(text,sizeof text,
        "{.vertex=0x%llXull,.fragment=0x%llXull,.samples=%u,.a2c=%u,.color=%u,.depth=%u,.stencil=%u,.blend=%u,.mask=%u,.srcRGB=%u,.dstRGB=%u,.opRGB=%u,.srcAlpha=%u,.dstAlpha=%u,.opAlpha=%u,.attributes={",
        (unsigned long long)r->vertex,(unsigned long long)r->fragment,r->samples,r->a2c,r->color,r->depth,r->stencil,r->blend,r->mask,r->srcRGB,r->dstRGB,r->opRGB,r->srcAlpha,r->dstAlpha,r->opAlpha);
    for (int i=0;i<31;++i) if(r->attributes[i].format) n+=snprintf(text+n,sizeof text-n,"[%d]={%u,%u,%u},",i,r->attributes[i].format,r->attributes[i].offset,r->attributes[i].buffer);
    n+=snprintf(text+n,sizeof text-n,"},.layouts={");
    for (int i=0;i<31;++i) if(r->layouts[i].stride) n+=snprintf(text+n,sizeof text-n,"[%d]={%u,%u,%u},",i,r->layouts[i].stride,r->layouts[i].step,r->layouts[i].rate);
    snprintf(text+n,sizeof text-n,r->gbuffer ? "},.gbuffer=%u}," : "}},",r->gbuffer);
    diag_event("pipeline_recipe: %s %s",pass,text);
}
id<MTLRenderPipelineState> pipeline_build_device(id<MTLDevice> device, MTLRenderPipelineDescriptor *d, const char *pass, NSError **error) {
    int measure=on_frame_path();
    if (measure) {
        __atomic_add_fetch(&frame_builds,1,__ATOMIC_RELAXED);
        if (!strcmp(pass,"edr") || !strcmp(pass,"lamp_post_init") || !strcmp(pass,"ao_depth") || !strcmp(pass,"x_contact_smoke_multiply") || !strcmp(pass,"x_pso")) {
            __atomic_add_fetch(&known_builds,1,__ATOMIC_RELAXED);
            diag_event("pipeline_known_miss: pass=%s",pass);
        }
        diag_event("pipeline_build: pass=%s",pass);
    }
    int startup=diag_on && __atomic_load_n(&loading,__ATOMIC_ACQUIRE);
    uint64_t start=(measure || startup) ? host_ticks() : 0;
    id<MTLRenderPipelineState> p=[device newRenderPipelineStateWithDescriptor:d error:error];
    if (!p) blackbox_error(BB_ERR_METAL, BB_OP_PIPELINE, error && *error ? (*error).code : 0, 0, 0, 0);
    if(measure) {
        uint64_t spent=host_ticks()-start;
        __atomic_add_fetch(&frame_ns,spent,__ATOMIC_RELAXED);
        diag_event("pipeline_build_ms: pass=%s ms=%.3f",pass,spent/1e6);
    }
    if(startup) diag_event("startup_pipeline_ms: pass=%s ms=%.3f queue=%s", pass,
        (host_ticks()-start)/1e6, dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL));
    return p;
}
static NSMutableData *cache_key(MTLRenderPipelineDescriptor *d, const PipelineRecipe *r) {
    NSMutableData *key=[NSMutableData dataWithBytes:r length:sizeof *r];
    // Scene recipes use attachment zero; post downscale also writes an MRT.
    // Include every remaining attachment's complete blend/write state.
    for (int i=1;i<8;++i) {
        MTLRenderPipelineColorAttachmentDescriptor *c=d.colorAttachments[i];
        uint32_t a[]={ (uint32_t)c.pixelFormat,c.blendingEnabled,(uint32_t)c.writeMask,
            (uint32_t)c.sourceRGBBlendFactor,(uint32_t)c.destinationRGBBlendFactor,(uint32_t)c.rgbBlendOperation,
            (uint32_t)c.sourceAlphaBlendFactor,(uint32_t)c.destinationAlphaBlendFactor,(uint32_t)c.alphaBlendOperation };
        [key appendBytes:a length:sizeof a];
    }
    return key;
}
// persist: the recipe holds stable shader keys (translated shaders), not process pointers.
static id<MTLRenderPipelineState> cached(MTLRenderPipelineDescriptor *d, PipelineRecipe r, NSData *key, int persist, const char *pass, NSError **error) {
    pthread_mutex_lock(&pipeline_cache_mu);
    id<MTLRenderPipelineState> p=states[key];
    pthread_mutex_unlock(&pipeline_cache_mu);
    if(p) return p;
    int frame = on_frame_path();
    // Grass first-use pipelines compile asynchronously. Count those cache
    // misses alongside synchronous builds.
    if (diag_on && !frame && !strcmp(pass, "beam_grass")) record(&r, pass);
    if(frame) {
        record(&r,pass);
        for(size_t i=0;i<sizeof recipes/sizeof *recipes;++i) {
            PipelineRecipe listed=recipes[i];
            if (!listed.samples) listed.samples=r.samples;
            if(memcmp(&r,&listed,sizeof r))continue;
            __atomic_add_fetch(&known_builds,1,__ATOMIC_RELAXED);
            diag_event("pipeline_known_miss: recipe=%zu pass=%s",i,pass); break;
        }
        if(persist && history_known(&r)) diag_event("pipeline_history_miss: pass=%s",pass);
    }
    p=pipeline_build_device(mtl,d,pass,error);
    if(p) {
        pthread_mutex_lock(&pipeline_cache_mu);
        if(!states) states=[NSMutableDictionary new];
        // Demand misses compile immediately, including a recipe still in flight.
        // Keep the first publication; duplicate builders return the same object.
        id<MTLRenderPipelineState> published=states[key];
        if (published) p=published; else states[key]=p;
        pthread_mutex_unlock(&pipeline_cache_mu);
        if(persist && strcmp(pass,"prewarm")
#if NFS_GAME == NFS_GAME_PRIVATE
           && r.gbuffer
#endif
        ) history_note(&r);
    }
    return p;
}
#if NFS_GAME == NFS_GAME_MW
// The SDR visual treatment and raindrops each use one immutable embedded
// library. Their callers retain the last PSO, so keep the other AA states here.
static id<MTLRenderPipelineState> post_aa_state(MTLRenderPipelineDescriptor *d,
    const char *family, const char *pass, NSError **error) {
    PipelineRecipe r=describe(d,0,0);
    NSMutableData *key=cache_key(d,&r);
    [key appendBytes:family length:strlen(family)+1];
    return cached(d,r,key,0,pass,error);
}
static id<MTLRenderPipelineState> post_aa(MTLRenderPipelineDescriptor *d,
    const char *family, const char *pass, NSError **error) {
    id<MTLRenderPipelineState> p=post_aa_state(d,family,pass,error);
    if (!p || !enabled() || !__atomic_load_n(&loading,__ATOMIC_ACQUIRE)) return p;

    MTLRenderPipelineDescriptor *variant=[d copy];
    uint32_t samples[4]={1};
    uint32_t count=1+render_msaa_levels(samples+1);
    unsigned formats=!strcmp(family,"raindrops_prepare") ? 2 : 1;
    for (unsigned i=0; i<formats; ++i) {
        variant.colorAttachments[0].pixelFormat=i ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm;
        for (uint32_t j=0; j<count; ++j) {
            variant.rasterSampleCount=samples[j];
            if (!post_aa_state(variant,family,"prewarm",NULL) && diag_on)
                diag_event("pipeline_prewarm: failed=%s aa=%u",family,samples[j]);
        }
    }
    return p;
}
#endif
id<MTLRenderPipelineState> pipeline_build(MTLRenderPipelineDescriptor *d, const char *pass, NSError **error) {
#if NFS_GAME == NFS_GAME_MW
    if (!strcmp(pass,"raindrops_prepare") || !strcmp(pass,"x_vt_ms")) return post_aa(d,pass,pass,error);
#endif
    return pipeline_build_device(mtl,d,pass,error);
}
id<MTLRenderPipelineState> pipeline_cached(MTLRenderPipelineDescriptor *d, uint64_t v, uint64_t f, const char *pass, NSError **error) {
    PipelineRecipe r=describe(d,v,f);
    return cached(d,r,[NSData dataWithBytes:&r length:sizeof r],1,pass,error);
}
id<MTLRenderPipelineState> pipeline_cached_gbuffer(MTLRenderPipelineDescriptor *d, uint64_t v,
    uint64_t f, unsigned mode, const char *pass, NSError **error) {
    PipelineRecipe r=describe(d,v,f);
    r.gbuffer=mode;
    return cached(d,r,cache_key(d,&r),1,pass,error);
}
#if NFS_GAME == NFS_GAME_MW
static const uint64_t car_contact_key = 0x434152534841444full;
static id<MTLFunction> (^car_contact_stage)(uint64_t);
static BOOL car_contact_float_scene;

void pipeline_car_contact_register(id<MTLFunction> (^stage)(uint64_t), BOOL float_scene) {
    car_contact_stage = [stage copy];
    car_contact_float_scene = float_scene;
}

id<MTLFunction> pipeline_car_contact_fragment(uint64_t key) {
    pthread_mutex_lock(&pipeline_cache_mu);
    id<MTLFunction> fragment = functions[@(key ^ car_contact_key)];
    pthread_mutex_unlock(&pipeline_cache_mu);
    return fragment;
}

id<MTLRenderPipelineState> pipeline_cached_car_contact(MTLRenderPipelineDescriptor *d, uint64_t v,
    uint64_t f, unsigned mode, NSError **error) {
    PipelineRecipe r = describe(d, v, f ^ car_contact_key);
    r.gbuffer = mode;
    return cached(d, r, cache_key(d, &r), 0, "ray car contact", error);
}
#endif
id<MTLRenderPipelineState> pipeline_cached_library(MTLRenderPipelineDescriptor *d, id<MTLLibrary> library, const char *pass, NSError **error) {
    if (!library || !d.vertexFunction || !d.fragmentFunction) return nil;
#if NFS_GAME == NFS_GAME_MW
    // This descriptor seeds the same SDR pipeline family even when boot AA is Off.
    if (!strcmp(pass,"x_pso") && [d.fragmentFunction.name isEqualToString:@"fs_vt"] &&
        d.colorAttachments[0].pixelFormat==MTLPixelFormatBGRA8Unorm)
        return post_aa(d,"x_vt_ms",pass,error);
#endif
    pthread_mutex_lock(&pipeline_cache_mu);
    if (!libraries) libraries=[NSMutableSet new];
    [libraries addObject:library]; // prevent address reuse while a cached PSO exists
    pthread_mutex_unlock(&pipeline_cache_mu);
    PipelineRecipe r=describe(d,(uint64_t)(__bridge void *)library,0);
    NSMutableData *key=cache_key(d,&r);
    // Exact names, including terminators: variants of one library cannot alias.
    for (NSString *name in @[d.vertexFunction.name,d.fragmentFunction.name])
        [key appendBytes:name.UTF8String length:strlen(name.UTF8String)+1];
    return cached(d,r,key,0,pass,error);
}
#if NFS_GAME == NFS_GAME_MW
// Owned by the guest thread from device creation to the first race load.
static dispatch_group_t catalogue_jobs;
static dispatch_group_t alternate_aa_jobs[4];
static NSMutableSet<NSData *> *alternate_aa_recipes[4];
static uint64_t catalogue_wait_start;

// Supplemental passes follow the initial work on each serial queue. They
// can overlap world loading and never hold BeginWorldLoad at the barrier.
#define PREWARM_BACKGROUND UINT32_MAX
static void prewarm_dispatch(dispatch_queue_t queue, unsigned aa_index, dispatch_block_t build) {
    if (aa_index == PREWARM_BACKGROUND) {
        dispatch_async(queue, build);
        return;
    }
    if (!aa_index) {
        dispatch_group_async(catalogue_jobs, queue, build);
        return;
    }
    dispatch_group_t ready = alternate_aa_jobs[aa_index];
    dispatch_group_enter(ready);
    dispatch_group_notify(catalogue_jobs, queue, ^{
        build();
        dispatch_group_leave(ready);
    });
}
#endif
static void prewarm_resolved_recipe(dispatch_queue_t queue, NSMutableSet<NSData *> *scheduled,
                                     PipelineRecipe r, size_t index, unsigned aa_index) {
    if (!r.vertex) return;
    NSData *key=[NSData dataWithBytes:&r length:sizeof r];
    if ([scheduled containsObject:key]) return;
    [scheduled addObject:key];
    // Descriptor construction and Metal compilation stay on the shader queues.
#if NFS_GAME == NFS_GAME_MW
    prewarm_dispatch(queue, aa_index, ^{ @autoreleasepool {
#else
    dispatch_async(queue, ^{ @autoreleasepool {
#endif
        MTLRenderPipelineDescriptor *d=descriptor(&r);
        if (!d) {
            if (diag_on) diag_event("pipeline_prewarm: missing_shader=%zu gbuffer=%u",index,r.gbuffer);
            return;
        }
        NSError *error=nil;
        id<MTLRenderPipelineState> pso=r.gbuffer
            ? pipeline_cached_gbuffer(d,r.vertex,r.fragment,r.gbuffer,"prewarm",&error)
            : pipeline_cached(d,r.vertex,r.fragment,"prewarm",&error);
        if (!pso && diag_on)
            diag_event("pipeline_prewarm: failed=%zu %s",index,error.localizedDescription.UTF8String);
    }});
}
#if NFS_GAME == NFS_GAME_MW
static void prewarm_alternate_samples(dispatch_queue_t queue, PipelineRecipe recipe, size_t index) {
    if (recipe.samples) return;
    for (unsigned i=1; i<scene_aa_count; ++i) {
        recipe.samples=scene_aa_samples[i];
        // Keep fixed-sample recipes eligible for the initial catalogue
        // even when an alternate scene recipe matches their descriptor.
        prewarm_resolved_recipe(queue,alternate_aa_recipes[i],recipe,index,i);
    }
}
#endif
static void prewarm_recipe(dispatch_queue_t queue, NSMutableSet<NSData *> *scheduled,
                           PipelineRecipe recipe, size_t index) {
    prewarm_resolved_recipe(queue,scheduled,resolve_recipe(recipe),index,0);
#if NFS_GAME == NFS_GAME_MW
    prewarm_alternate_samples(queue,recipe,index);
#endif
}
static void prewarm_recipes(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled,
                            const PipelineRecipe *table, size_t count) {
    for (size_t i=0; i<count; ++i)
        prewarm_recipe(queues[i%4],scheduled,table[i],i);
}
// Optional material and lighting stages are published only when enabled.
// Schedule their observed states after the opening passes, without waiting.
static void prewarm_race_states(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled) {
    for (size_t i=0; i<sizeof race_state_recipes / sizeof *race_state_recipes; ++i) {
        PipelineRecipe r=race_state_recipes[i];
        if (r.gbuffer && !gbuffer_stage_function) continue;
#if NFS_GAME == NFS_GAME_PRIVATE
        extern uint64_t carbon_coat_recipe_key(uint64_t);
        r.vertex=carbon_coat_recipe_key(r.vertex);
        r.fragment=carbon_coat_recipe_key(r.fragment);
#endif
        pthread_mutex_lock(&pipeline_cache_mu);
        BOOL ready=functions[@(r.vertex)] && functions[@(r.fragment)];
        pthread_mutex_unlock(&pipeline_cache_mu);
        if (!ready) continue;
#if NFS_GAME == NFS_GAME_MW
        prewarm_resolved_recipe(queues[i%4],scheduled,resolve_recipe(r),i,PREWARM_BACKGROUND);
        prewarm_alternate_samples(queues[i%4],r,i);
#else
        prewarm_recipe(queues[i%4],scheduled,r,i);
        // The first swap chain can precede the race AA setting.
        if (!r.samples && scene_sample_count != 2) {
            r.samples=2;
            prewarm_recipe(queues[i%4],scheduled,r,i);
        }
#endif
    }
}
// Observed main-scene side-buffer recipes, in first-use order. An unset sample
// count follows the scene AA selected at device creation.
static const PipelineRecipe gbuffer_recipes[] = {
#if NFS_GAME == NFS_GAME_MW
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x181B67F3660CFA84ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x5EC4C82A53FE1A4Full,.fragment=0x179D279C6B67E6CAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA30FF4692F040506ull,.fragment=0x44331735A8D86160ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xD23D672E82035832ull,.fragment=0x12C36106BE70F51Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xCD4F73B949AEBF49ull,.fragment=0xE35BED5E66F8B15Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x713EA1F935D35FBFull,.fragment=0x8B57A5F7E8BC8BFAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x41E307FC0865E15Aull,.fragment=0xDC737DE47EE47CE6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x2F04AEFF7AB8E808ull,.fragment=0xF5042C6B5CF81D54ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x17CBDEEB355864FEull,.fragment=0xADE81D735C0E07Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0xA8E607594F21B395ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x485E992A8B984165ull,.fragment=0xE604D4982165AA43ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x17CBDEEB355864FEull,.fragment=0x6C2BFCC28133F85Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0x63945F44A614DA61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x485E992A8B984165ull,.fragment=0x9AFBCAC133865857ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x102FE4DEE25A72E6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x6DCA519442107052ull,.fragment=0xD00FED10E79CDE4Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xB0C0440EFE3C0BD4ull,.fragment=0xC8FBECD5A58C724Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xF0E03BDCF8F9A06Eull,.fragment=0x91BE4A3A04A06E6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x70CAEBFE51D092B2ull,.fragment=0x890694C4F920F92Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x8B3188FD11BFAA3Aull,.fragment=0xDB3FFC804BD92681ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},[2]={29,36,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xB00AB72EC88FE1EDull,.fragment=0x18D77BC19A539A77ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xD674460AFF5DF179ull,.fragment=0x168C9F2AD323A434ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xD674460AFF5DF179ull,.fragment=0x297EDBA9F9D6EAD9ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xA30FF4692F040506ull,.fragment=0x44331735A8D86160ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0xA02E2C799617F2D4ull,.fragment=0x82B69DB5625202B2ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x6DCA519442107052ull,.fragment=0xD00FED10E79CDE4Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xCD4F73B949AEBF49ull,.fragment=0xE35BED5E66F8B15Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x713EA1F935D35FBFull,.fragment=0x8B57A5F7E8BC8BFAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0xD674460AFF5DF179ull,.fragment=0x297EDBA9F9D6EAD9ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xDFBD40529DC4C45Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer material
    {.vertex=0x485E992A8B984165ull,.fragment=0x9AFBCAC133865857ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x41E307FC0865E15Aull,.fragment=0xDC737DE47EE47CE6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=3}, // gbuffer material
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0xA8E607594F21B395ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x102FE4DEE25A72E6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x2F04AEFF7AB8E808ull,.fragment=0xF5042C6B5CF81D54ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0x485E992A8B984165ull,.fragment=0xE604D4982165AA43ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x713B3BF935D07C96ull,.fragment=0x8B5B0BF7E8BF6F23ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0xE7C433EDE57DF193ull,.fragment=0x63945F44A614DA61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xB00AB72EC88FE1EDull,.fragment=0x18D77BC19A539A77ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xD674460AFF5DF179ull,.fragment=0x168C9F2AD323A434ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x43073A718536DE6Eull,.fragment=0xE42A5D3DFF0B3AC8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA3135A692F06E82Full,.fragment=0x44367D35A8DB4489ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xB007512EC88CFEC4ull,.fragment=0x18D415C19A50B74Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xB15B33C7308E1130ull,.fragment=0xCB506408952AE845ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x713B3BF935D07C96ull,.fragment=0x8B5B0BF7E8BF6F23ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xAA953CF3B71B069Dull,.fragment=0x4525B2DC2D99A229ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x41E66DFC0868C483ull,.fragment=0xDC76E3E47EE7600Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0x475A064017CB1D3Dull,.fragment=0x170C8363454B21FBull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x8FF20D50C918CEB8ull,.fragment=0xDFB9DA529DC1E132ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0x8FF20D50C918CEB8ull,.fragment=0xDFB9DA529DC1E132ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0xCEFBF507D0EBC170ull,.fragment=0x94FB7273B32AF6BCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x2F0814FF7ABBCB31ull,.fragment=0xF507926B5CFB007Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xD670E00AFF5B0E50ull,.fragment=0x1690052AD326875Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x865DB19DF29E51Aull,.fragment=0x25F6C6A8CDCE403Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x485B332A8B955E3Cull,.fragment=0xE6016E982162C71Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xCEFBF507D0EBC170ull,.fragment=0xD96A6854FB2A4A6Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xD670E00AFF5B0E50ull,.fragment=0x297B75A9F9D407B0ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x865DB19DF29E51Aull,.fragment=0xDB185C8F2E4109C8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x485B332A8B955E3Cull,.fragment=0x9AF864C13383752Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xB6905E6241B3206Eull,.fragment=0x10334ADEE25D560Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x97049AED6CCB4FA7ull,.fragment=0xA8117D233D987B61ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xAD48AC75000CD218ull,.fragment=0xC2379A4BFC53380Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={29,24,0},},.layouts={[0]={32,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x2F0814FF7ABBCB31ull,.fragment=0x3976884CA4FA542Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xA8675322356567FDull,.fragment=0xFB0484B8DD537EEFull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x83B3B5C90D7C9A2ull,.fragment=0xDAEDBCD1DFEEEE50ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x68475B543AA7D363ull,.fragment=0x3AF9DCC989BEF811ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xC845E34BE46C5080ull,.fragment=0x1AE314E28C5A6772ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xEF14D187D573A92ull,.fragment=0x997510444EBED14Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x6EFD6D1027274453ull,.fragment=0xF981303BF88EDB0Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x4EE6A52929C2B3B4ull,.fragment=0x597FB833A253582Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xAEF2C520D392BD75ull,.fragment=0xB98BD82B4C2361EBull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x43073A718536DE6Eull,.fragment=0xE42A5D3DFF0B3AC8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xB15B33C7308E1130ull,.fragment=0xCB506408952AE845ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xAA953CF3B71B069Dull,.fragment=0x4525B2DC2D99A229ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x41E66DFC0868C483ull,.fragment=0xDC76E3E47EE7600Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=3}, // gbuffer material
    {.vertex=0x475A064017CB1D3Dull,.fragment=0x170C8363454B21FBull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x5FD6489A4DB7E44Full,.fragment=0xAAAE35ADE895AFull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xF72779A29F05A235ull,.fragment=0x97FBDF3DFF365395ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0x8FF20D50C918CEB8ull,.fragment=0xDFB9DA529DC1E132ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer material
    {.vertex=0xCEFBF507D0EBC170ull,.fragment=0x94FB7273B32AF6BCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x2F0814FF7ABBCB31ull,.fragment=0xF507926B5CFB007Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0xD670E00AFF5B0E50ull,.fragment=0x1690052AD326875Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xDAFA0FF77A8156E8ull,.fragment=0xCC660E64C1559E3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x43A8DEEF29339902ull,.fragment=0x3514DD5C7007E054ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0x865DB19DF29E51Aull,.fragment=0x25F6C6A8CDCE403Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xA3135A692F06E82Full,.fragment=0x44367D35A8DB4489ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0xB007512EC88CFEC4ull,.fragment=0x18D415C19A50B74Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xCEFBF507D0EBC170ull,.fragment=0xD96A6854FB2A4A6Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x485B332A8B955E3Cull,.fragment=0xE6016E982162C71Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0xD670E00AFF5B0E50ull,.fragment=0x297B75A9F9D407B0ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x865DB19DF29E51Aull,.fragment=0xDB185C8F2E4109C8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xB6905E6241B3206Eull,.fragment=0x10334ADEE25D560Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xEF14D187D573A92ull,.fragment=0xD4F0CA845F966FDEull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x6EFD6D1027274453ull,.fragment=0x34FCEA7C0966799Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x4EE6A52929C2B3B4ull,.fragment=0x1510C2525A540478ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xAEF2C520D392BD75ull,.fragment=0x751CE24A04240E39ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x2F0814FF7ABBCB31ull,.fragment=0x3976884CA4FA542Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0x5FD6489A4DB7E44Full,.fragment=0xAAAE35ADE895AFull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x485B332A8B955E3Cull,.fragment=0x9AF864C13383752Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0xF72779A29F05A235ull,.fragment=0x97FBDF3DFF365395ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=3}, // gbuffer material
    {.vertex=0xDAFA0FF77A8156E8ull,.fragment=0xCC660E64C1559E3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x43A8DEEF29339902ull,.fragment=0x3514DD5C7007E054ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=3}, // gbuffer material
    {.vertex=0xB6905E6241B3206Eull,.fragment=0x4857D4DC15B37D69ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x6DCA519442107052ull,.fragment=0x8849C6ECC21C1362ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xB6905E6241B3206Eull,.fragment=0x4857D4DC15B37D69ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x6DCA519442107052ull,.fragment=0x8849C6ECC21C1362ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xF0E3A1DCF8FC8397ull,.fragment=0x91F4AA3A04CEA0Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xF0E3A1DCF8FC8397ull,.fragment=0x91F4AA3A04CEA0Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    // Rain race with the chase/hood/bumper camera cycle: side-buffer exports of
    // world and grass shells first met there (0-32 s into the race).
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x6291D8735225B783ull,.fragment=0xE7F7F28253557CFCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=2}, // gbuffer draw
    {.vertex=0x2F04AEFF7AB8E808ull,.fragment=0x3973224CA4F77106ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x2F04AEFF7AB8E808ull,.fragment=0x3973224CA4F77106ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer grass
    {.vertex=0xA863ED22356284D4ull,.fragment=0xFB011EB8DD509BC6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x83EA15C90DAACCBull,.fragment=0xDAF122D1DFF1D179ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x6843F5543AA4F03Aull,.fragment=0x3AF676C989BC14E8ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xC849494BE46F33A9ull,.fragment=0x1AE67AE28C5D4A9Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xEF4B3187D5A1DBBull,.fragment=0x997876444EC1B475ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x6EFA07102724612Aull,.fragment=0xF97DCA3BF88BF7E4ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x4EEA0B2929C596DDull,.fragment=0x59831E33A2563B53ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xAEEF5F20D38FDA4Cull,.fragment=0xB988722B4C207EC2ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xC73474161E8B19C6ull,.fragment=0x2C1F5EBBE35EE526ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xF72413A29F02BF0Cull,.fragment=0x97F8793DFF33706Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0xC73474161E8B19C6ull,.fragment=0x2C1F5EBBE35EE526ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xF72413A29F02BF0Cull,.fragment=0x97F8793DFF33706Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=3}, // gbuffer material
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE0993A6CB2DF28B3ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0x3518435C700AC37Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0xF690369B26DB6581ull,.fragment=0xE0993A6CB2DF28B3ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x43AC44EF29367C2Bull,.fragment=0x3518435C700AC37Dull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=3}, // gbuffer material
    {.vertex=0xEF4B3187D5A1DBBull,.fragment=0xD4F430845F995307ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x6EFA07102724612Aull,.fragment=0x34F9847C09639676ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x4EEA0B2929C596DDull,.fragment=0x151428525A56E7A1ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xAEEF5F20D38FDA4Cull,.fragment=0x75197C4A04212B10ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
#else
    {.vertex=0x7BEC19752F0E5F31ull,.fragment=0x319E4005F4B7D76Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x7BEC19752F0E5F31ull,.fragment=0x319E4005F4B7D76Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA4411572B8990948ull,.fragment=0x1BE1F8E098778590ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},[3]={30,12,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xD6402BE2AED7B8AAull,.fragment=0x13DE23F0D3A1C35Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,36,0},},.layouts={[0]={52,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x70FC90B486B8B99Cull,.fragment=0xB6B26550654E1DB9ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,36,0},},.layouts={[0]={52,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x428A561CB3B49004ull,.fragment=0xA09E5A1A4F4E5B3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={29,28,0},},.layouts={[0]={48,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x96C81C082DB219C6ull,.fragment=0xBC95799C5206159Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,24,0},[2]={29,12,0},[3]={30,36,0},},.layouts={[0]={48,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x1CD3DE52A0813F3Full,.fragment=0x9D84304E1BCEA2B3ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={30,24,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA4411572B8990948ull,.fragment=0x1BE1F8E098778590ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},[3]={30,12,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x70FC90B486B8B99Cull,.fragment=0xB6B26550654E1DB9ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,36,0},},.layouts={[0]={52,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA4411572B8990948ull,.fragment=0x1BE1F8E098778590ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},[3]={30,12,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x51D6747B84EB0C51ull,.fragment=0x1C8648B2ECD5C565ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=15,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={31,0,0},[1]={29,16,0},},.layouts={[0]={80,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA44C8FC4A0BD8985ull,.fragment=0xF783E08669721E5Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x5BCD154E0D514DE2ull,.fragment=0x323D5114D49297F0ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={29,28,0},},.layouts={[0]={48,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xBD56563C8A41D4BEull,.fragment=0xEF651445D2E309FDull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x96C81C082DB219C6ull,.fragment=0xBC95799C5206159Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,24,0},[2]={29,12,0},[3]={30,36,0},},.layouts={[0]={48,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x5BCD154E0D514DE2ull,.fragment=0x323D5114D49297F0ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={29,28,0},},.layouts={[0]={48,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x428A561CB3B49004ull,.fragment=0xA09E5A1A4F4E5B3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={29,28,0},},.layouts={[0]={48,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x407591D2D90C2172ull,.fragment=0xFABF8552ACEC8B9Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={31,24,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xBB7BFB91147E727Bull,.fragment=0xC14F30363AC8C92Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={31,24,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x7BEC19752F0E5F31ull,.fragment=0x319E4005F4B7D76Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={29,28,0},},.layouts={[0]={44,1,1},},.gbuffer=2}, // gbuffer draw
    {.vertex=0xA4411572B8990948ull,.fragment=0x1BE1F8E098778590ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},[3]={30,12,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xD6402BE2AED7B8AAull,.fragment=0x13DE23F0D3A1C35Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,36,0},},.layouts={[0]={52,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x70FC90B486B8B99Cull,.fragment=0xB6B26550654E1DB9ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,36,0},},.layouts={[0]={52,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x428A561CB3B49004ull,.fragment=0xA09E5A1A4F4E5B3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={29,28,0},},.layouts={[0]={48,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x96C81C082DB219C6ull,.fragment=0xBC95799C5206159Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,24,0},[2]={29,12,0},[3]={30,36,0},},.layouts={[0]={48,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x1CD3DE52A0813F3Full,.fragment=0x9D84304E1BCEA2B3ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={30,24,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x5BCD154E0D514DE2ull,.fragment=0x323D5114D49297F0ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={29,28,0},},.layouts={[0]={48,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xAE1B1B720635E0F6ull,.fragment=0xD142D8A630D2B242ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={31,24,0},[4]={28,40,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA44C8FC4A0BD8985ull,.fragment=0xF783E08669721E5Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xBD56563C8A41D4BEull,.fragment=0xEF651445D2E309FDull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,24,0},[2]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xAE1B1B720635E0F6ull,.fragment=0xD142D8A630D2B242ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},[3]={31,24,0},[4]={28,40,0},},.layouts={[0]={44,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA44C8FC4A0BD8985ull,.fragment=0xF783E08669721E5Eull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=15,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={24,1,1},},.gbuffer=1}, // gbuffer draw
#endif
    // Dusk race with AI traffic and a pursuit: side-buffer exports met 7-29 s into the race.
    {.vertex=0x1191F37C28B03669ull,.fragment=0x6B6EE3CE39ACF9FCull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x2328AA47D62FF5EBull,.fragment=0xC4212D5701B236CDull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x311E260D8CB654Cull,.fragment=0x241FB54EAB76B3EAull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x631E0258829B6F0Dull,.fragment=0x842BD5465546BDABull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xB185D3847EE02CA8ull,.fragment=0xCB7B03C5E37D03BDull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xC31C8A502C5FEC2Aull,.fragment=0x64150D5F57E22D0Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xD1475BF0DFA08657ull,.fragment=0x2B4EEC003EEF6562ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xF0E03BDCF8F9A06Eull,.fragment=0x91BE4A3A04A06E6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0xF17B2B952B4BA5CAull,.fragment=0xB705BD68FE87CDFull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
#if NFS_GAME == NFS_GAME_MW
    // Noon race and a free-roam pursuit: side-buffer exports met on the road (water, grass, signs).
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x48546EDC15B09A40ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xA3BEABE96BAC71A7ull,.fragment=0x48546EDC15B09A40ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2831A1E4BCEDFBA7ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x178AC465012A8B89ull,.fragment=0x2603CBF617A84215ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x43565BBBA8937634ull,.fragment=0xC5FEB0D6DD064F00ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0x41E307FC0865E15Aull,.fragment=0xDC737DE47EE47CE6ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[29]={28,0,29},},.layouts={[0]={36,1,1},[29]={4,1,1},},.gbuffer=1}, // gbuffer material
    {.vertex=0x19BC3719E8FCC599ull,.fragment=0x14A736A8C401260Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer aux
    {.vertex=0x3A6125718051C2ECull,.fragment=0xDB84483DFA261F46ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer water
    {.vertex=0x3A6125718051C2ECull,.fragment=0xDB84483DFA261F46ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer water
    {.vertex=0x19BC3719E8FCC599ull,.fragment=0xC9C8CC8F2473EF9Bull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=1,.dstRGB=1,.opRGB=0,.srcAlpha=1,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer aux
    {.vertex=0x276CD94301517EABull,.fragment=0xE8F396F8900459D5ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=1,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0},},.layouts={[0]={32,1,1},},.gbuffer=1}, // gbuffer draw
    {.vertex=0xC655E007CC06A5EEull,.fragment=0x8C555D73AE45DB3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer water
    {.vertex=0xC655E007CC06A5EEull,.fragment=0x8C555D73AE45DB3Aull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer water
    {.vertex=0xA863ED22356284D4ull,.fragment=0x460A288FCB2FEDB2ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x83EA15C90DAACCBull,.fragment=0x25CF8CEB7F7F07EDull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0x6843F5543AA4F03Aull,.fragment=0x85D4E0E329494B5Cull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xC849494BE46F33A9ull,.fragment=0x65C4E4FC2BEA810Full,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=1,.opRGB=0,.srcAlpha=4,.dstAlpha=1,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},[4]={31,44,0},},.layouts={[0]={60,1,1},},.gbuffer=1}, // gbuffer grass
    {.vertex=0xC655E007CC06A5EEull,.fragment=0xD0C45354F6452EECull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1}, // gbuffer water
    {.vertex=0xC655E007CC06A5EEull,.fragment=0xD0C45354F6452EECull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=1,.dstRGB=0,.opRGB=0,.srcAlpha=1,.dstAlpha=0,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3}, // gbuffer water
#endif
};
#if NFS_GAME == NFS_GAME_MW
extern int render_tree_variants_enabled(void);
// Zero-alpha fringe, foliage depth-only and depth-equal colour, in that order.
static const PipelineRecipe tree_gbuffer_recipes[] = {
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0xF4ECA0533AC499BBull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0x347AC05511C419DBull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0x8FF57350C91BB1E1ull,.fragment=0x552590524F44D9ABull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3},
};

static const PipelineRecipe tree_beam_gbuffer_recipes[] = {
    {.vertex=0x8FF20D50C918CEB8ull,.fragment=0xF4E93A533AC1B692ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0x8FF20D50C918CEB8ull,.fragment=0x347AC05511C419DBull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=0,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=1},
    {.vertex=0x8FF20D50C918CEB8ull,.fragment=0x55222A524F41F682ull,.samples=0,.a2c=0,.color=80,.depth=260,.stencil=260,.blend=0,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,.attributes={[0]={30,0,0},[1]={30,12,0},[2]={42,24,0},[3]={29,28,0},},.layouts={[0]={36,1,1},},.gbuffer=3},
};
#endif
static void prewarm_gbuffer(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled) {
    if (!gbuffer_stage_function) return;
    NSUInteger before=scheduled.count;
    prewarm_recipes(queues,scheduled,gbuffer_recipes,sizeof gbuffer_recipes / sizeof *gbuffer_recipes);
#if NFS_GAME == NFS_GAME_MW
    if (render_tree_variants_enabled()) {
        prewarm_recipes(queues,scheduled,tree_gbuffer_recipes,sizeof tree_gbuffer_recipes / sizeof *tree_gbuffer_recipes);
        if (headlights_enabled() && headlights_night_enabled())
            prewarm_recipes(queues,scheduled,tree_beam_gbuffer_recipes,sizeof tree_beam_gbuffer_recipes / sizeof *tree_beam_gbuffer_recipes);
    }
#endif
    if (diag_on) diag_event("pipeline_prewarm: gbuffer_scheduled=%lu",(unsigned long)(scheduled.count-before));
}

#if NFS_GAME == NFS_GAME_MW
// Indices in recipes[] used before the side-buffer pass and during the first
// racing frames. Give those base states early queue slots when both catalogues
// are active. The normal sweep still schedules all remaining base states.
static const uint16_t gbuffer_early_base[] = {
    0,1,2,3,4,5,6,146,147,148,149,11,12,13,
    14,15,16,17,83,84,18,19,20,21,22,107,108,114,115,123,218,238,
    127,128,129,52,131,133,57,58,236,216,217,237,126,61,
};
// Start-of-race reflection and AO states used after the first side pass.
// Queue them before the rest of the base catalogue.
static const uint16_t gbuffer_intro_base[] = {
    93,203,226,232,208,227,233,207,63,64,95,97,
};
// Auxiliary and opaque draw descriptors also used with the side buffer bound.
static const uint16_t gbuffer_preserve_base[] = {178,192,240};
static const uint16_t gbuffer_surface_base[] = {240};
static void prewarm_base_subset(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled,
                                const uint16_t *indices, size_t count, unsigned mode) {
    for (size_t i=0; i<count; ++i) {
        size_t index=indices[i];
        if (index>=sizeof recipes / sizeof *recipes) continue;
        PipelineRecipe recipe=recipes[index];
        recipe.gbuffer=mode;
        prewarm_recipe(queues[i%4],scheduled,recipe,index);
    }
}
// Every main-scene base descriptor is also drawn with the side buffer bound
// (render_gbuffer_draw_mode): any draw may keep it, and an opaque draw that
// writes colour may export surface data. Derive those shells from the base rows.
static void prewarm_scene_shells(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled,
                                 const PipelineRecipe *table, size_t count) {
    const uint32_t rgb = MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue;
    NSUInteger before = scheduled.count;
    size_t n = 0;
    for (size_t i = 0; i < count; ++i) {
        PipelineRecipe r = table[i];
        if (r.samples || r.gbuffer || r.color != MTLPixelFormatBGRA8Unorm ||
            r.depth != MTLPixelFormatDepth32Float_Stencil8) continue;
        r.gbuffer = GBUFFER_PRESERVE;
        prewarm_recipe(queues[n++ % 4], scheduled, r, i);
        if (r.blend || !(r.mask & rgb)) continue;
        r.gbuffer = GBUFFER_SURFACE;
        prewarm_recipe(queues[n++ % 4], scheduled, r, i);
    }
    if (diag_on) diag_event("pipeline_prewarm: scene_shells_scheduled=%lu", (unsigned long)(scheduled.count - before));
}
// One grass layer: translated variant `variant` of a listed pair, its declaration and blend.
static PipelineRecipe grass_shell(size_t pair, uint32_t variant, int blend) {
    PipelineRecipe r = {
        .color = MTLPixelFormatBGRA8Unorm,
        .depth = MTLPixelFormatDepth32Float_Stencil8, .stencil = MTLPixelFormatDepth32Float_Stencil8,
        .mask = MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue,
        .srcRGB = MTLBlendFactorSourceAlpha, .dstRGB = MTLBlendFactorOne,
        .srcAlpha = MTLBlendFactorSourceAlpha, .dstAlpha = MTLBlendFactorOne,
        .attributes = {
            [0] = {MTLVertexFormatFloat3, 0, 0}, [1] = {MTLVertexFormatFloat3, 12, 0},
            [2] = {MTLVertexFormatUChar4Normalized_BGRA, 24, 0}, [3] = {MTLVertexFormatFloat2, 28, 0},
        },
    };
    unsigned stride = grass_beam_pairs[pair].stride;
    r.vertex = history_hash(&variant, sizeof variant, grass_beam_pairs[pair].vertex);
    r.fragment = history_hash(&variant, sizeof variant, grass_beam_pairs[pair].fragment);
    r.blend = blend;
    r.layouts[0] = (PipelineLayout){stride, MTLVertexStepFunctionPerVertex, 1};
    if (stride == 60) r.attributes[4] = (PipelineAttribute){MTLVertexFormatFloat4, 44, 0};
    return r;
}
static void prewarm_beam_grass(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled) {
    for (size_t i = 0; i < sizeof grass_beam_pairs / sizeof *grass_beam_pairs; ++i) {
        PipelineRecipe shells[5];
        unsigned first = grass_beam_pairs[i].first, count = grass_beam_pairs[i].count;
        for (unsigned j = 0; j < count; ++j) shells[j] = grass_shell(i, HL_RECEIVER | (first + j), j != 0);
        prewarm_recipes(queues, scheduled, shells, count);
    }
}
// Main-scene grass draws carry the side buffer. Each pair has five layers from
// its first variant (the first opaque, the rest blended); derive their shells,
// plain by day and lamp receivers at night. Variants that were never translated
// are skipped by descriptor().
static void prewarm_grass_shells(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled,
                                 uint32_t receiver) {
    NSUInteger before = scheduled.count;
    size_t n = 0;
    for (size_t i = 0; i < sizeof grass_beam_pairs / sizeof *grass_beam_pairs; ++i)
        for (unsigned j = 0; j < 5; ++j) {
            PipelineRecipe r = grass_shell(i, receiver | (grass_beam_pairs[i].first + j), j != 0);
            r.gbuffer = GBUFFER_PRESERVE;
            prewarm_recipe(queues[n++ % 4], scheduled, r, i);
            if (j) continue;
            r.gbuffer = GBUFFER_SURFACE;
            prewarm_recipe(queues[n++ % 4], scheduled, r, i);
        }
    if (diag_on) diag_event("pipeline_prewarm: grass_shells_scheduled=%lu", (unsigned long)(scheduled.count - before));
}

// The world-prelit car shadow strips use the scene AA and depth. They can be
// drawn with no side attachment or with the existing G-buffer contents preserved.
static const PipelineRecipe car_contact_recipe = {
    .vertex=0xB04ADA7FB6F80A4Full,.fragment=0x9095C4EB915DDCF8ull,.samples=0,.a2c=0,.color=80,
    .depth=260,.stencil=260,.blend=1,.mask=14,.srcRGB=4,.dstRGB=5,.opRGB=0,.srcAlpha=4,.dstAlpha=5,.opAlpha=0,
    .attributes={[0]={30,0,0},[1]={42,12,0},[2]={29,16,0}},.layouts={[0]={24,1,1}},
};

static void prewarm_car_contact(dispatch_queue_t queue) {
    if (!car_contact_stage) return;
    for (unsigned i = 0; i < scene_aa_count; ++i) {
        PipelineRecipe r = car_contact_recipe;
        r.samples = scene_aa_samples[i];
        prewarm_dispatch(queue, i, ^{ @autoreleasepool {
            MTLRenderPipelineDescriptor *base = descriptor(&r);
            if (!base) return;
            id<MTLFunction> fragment = car_contact_stage(r.fragment);
            if (!fragment) return;
            base.fragmentFunction = fragment;
            unsigned last_mode = gbuffer_stage_function ? GBUFFER_PRESERVE : 0;
            for (unsigned floating = 0; floating <= car_contact_float_scene; ++floating) {
                MTLRenderPipelineDescriptor *d = [base copy];
                if (floating) d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
                for (unsigned mode = 0; mode <= last_mode; ++mode) {
                    render_gbuffer_formats(d, mode);
                    NSError *error = nil;
                    uint64_t start = diag_on ? host_ticks() : 0;
                    id<MTLRenderPipelineState> pso = pipeline_cached_car_contact(d, r.vertex, r.fragment, mode, &error);
                    if (diag_on) diag_event("pipeline_prewarm: ray car contact samples=%lu color=%lu gbuffer=%u build_ms=%.3f ready=%d%s%s",
                        (unsigned long)d.rasterSampleCount, (unsigned long)d.colorAttachments[0].pixelFormat, mode, (host_ticks()-start)/1e6,
                        pso != nil, pso ? "" : " error=", pso ? "" : error.localizedDescription.UTF8String ?: "unknown");
                }
            }
            if (!i) pipeline_register_shader(r.fragment ^ car_contact_key, fragment);
        }});
    }
}

// HDR draws the scene into a float attachment with the same side-buffer state.
// Warm its startup AA count so switching the attachment does not rebuild the
// world catalogue during the drive.
static void prewarm_float_scene_recipes(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled) {
    if (!float_scene_on) return;
    NSArray<NSData *> *base=scheduled.allObjects;
    for (size_t i=0; i<base.count; ++i) {
        PipelineRecipe r;
        [base[i] getBytes:&r length:sizeof r];
        if (!r.gbuffer || r.samples != scene_sample_count || r.color != MTLPixelFormatBGRA8Unorm ||
            r.depth != MTLPixelFormatDepth32Float_Stencil8) continue;
        r.color=MTLPixelFormatRGBA16Float;
        dispatch_queue_t queue=queues[i%4];
        prewarm_recipe(queue,scheduled,r,i);
        // The world program used for grass also draws a multiplicative pass.
        if (r.gbuffer == GBUFFER_PRESERVE && r.blend && r.vertex == grass_beam_pairs[0].vertex &&
            r.fragment == grass_beam_pairs[0].fragment && r.srcRGB == MTLBlendFactorSourceAlpha &&
            r.dstRGB == MTLBlendFactorOne) {
            r.srcRGB=r.srcAlpha=MTLBlendFactorZero;
            r.dstRGB=r.dstAlpha=MTLBlendFactorOneMinusSourceColor;
            prewarm_recipe(queue,scheduled,r,i);
        }
    }
}

// The draw state supplies the alpha test dynamically, so the PSO key alone
// cannot distinguish alpha-tested and opaque uses of the same shader.
static int alpha_cutout_recipe(const PipelineRecipe *r) {
    if (r->samples <= 1 || r->blend || r->a2c) return 0;
    // Night chrome cutouts also draw with the side buffer preserved.
    if (r->fragment == 0x4164D1089B343BE8ull || r->fragment == 0xF99EAAE475B370FEull) return 1;
    if (r->gbuffer == GBUFFER_PRESERVE) return 0;
    switch (r->fragment) {
        // Headlight receivers in the night catalogue (base, clearcoat, trees).
        case 0xE42A5D3DFF0B3AC8ull: case 0x170C8363454B21FBull:
        case 0x94FB7273B32AF6BCull: case 0xD96A6854FB2A4A6Eull:
        case 0x25F6C6A8CDCE403Cull: case 0xDB185C8F2E4109C8ull:
        case 0x10334ADEE25D560Full: case 0x4857D4DC15B37D69ull:
        case 0x91F4AA3A04CEA0Full: case 0xDFB9DA529DC1E132ull:
        case 0x102FE4DEE25A72E6ull:
        case 0x2603CBF617A84215ull:
        case 0x2831A1E4BCEDFBA7ull:
        case 0x416837089B371F11ull: // physical chrome also receives cut-out draws
        case 0x48546EDC15B09A40ull:
        case 0x63945F44A614DA61ull:
        case 0x82B69DB5625202B2ull:
        case 0x91BE4A3A04A06E6ull:
        case 0xA8117D233D987B61ull:
        case 0xA8E607594F21B395ull:
        case 0xDFBD40529DC4C45Bull:
        case 0xE35BED5E66F8B15Cull:
        case 0xF9A210E475B65427ull: // another chrome permutation
            return 1;
        default:
            return 0;
    }
}

// Derive only variants whose translated stages were published at device load.
static void prewarm_material_recipe(dispatch_queue_t queue, NSMutableSet<NSData *> *scheduled,
                                    PipelineRecipe r, size_t index, uint32_t vertex_variant,
                                    uint32_t fragment_variant, int a2c, unsigned aa_index) {
    if (vertex_variant) r.vertex=history_hash(&vertex_variant,sizeof vertex_variant,r.vertex);
    r.fragment=history_hash(&fragment_variant,sizeof fragment_variant,r.fragment);
    pthread_mutex_lock(&pipeline_cache_mu);
    BOOL ready=functions[@(r.vertex)] && functions[@(r.fragment)];
    pthread_mutex_unlock(&pipeline_cache_mu);
    if (!ready) return;
    prewarm_resolved_recipe(queue,scheduled,r,index,aa_index);
    if (a2c && alpha_cutout_recipe(&r)) {
        r.a2c=1;
        prewarm_resolved_recipe(queue,scheduled,r,index,aa_index);
    }
}

static void prewarm_setting_recipes(dispatch_queue_t __strong queues[4], NSMutableSet<NSData *> *scheduled,
                                    unsigned aa_index) {
    const int a2c=settings_get("graphics.alpha_to_coverage") > 0;
    const int materials=settings_get("graphics.realworld_materials");
    const int chrome=materials == 2 || materials == 3;
    const int film=settings_get("graphics.road_film") > 0;
    const int x360_particles=settings_get("graphics.particles") == 3;
    const uint32_t night_chrome=MAT_VARIANT_REAL_CHROME | HL_RECEIVER;
    const int night=(chrome || film) && headlights_night_enabled();
    if (!a2c && !chrome && !film && !x360_particles) return;

    // Walk the unique resolved descriptors, including the derived side-buffer shells.
    NSArray<NSData *> *base=scheduled.allObjects;
    for (size_t i=0; i<base.count; ++i) {
        PipelineRecipe r;
        [base[i] getBytes:&r length:sizeof r];
        if (r.depth != MTLPixelFormatDepth32Float_Stencil8 ||
            (r.color != MTLPixelFormatBGRA8Unorm && !(float_scene_on && r.color == MTLPixelFormatRGBA16Float))) continue;
        dispatch_queue_t queue=queues[i%4];
        if (a2c && alpha_cutout_recipe(&r)) {
            PipelineRecipe cutout=r;
            cutout.a2c=1;
            prewarm_resolved_recipe(queue,scheduled,cutout,i,aa_index);
        }
        if (chrome && !r.blend) {
            prewarm_material_recipe(queue,scheduled,r,i,MAT_VARIANT_REAL_CHROME,MAT_VARIANT_REAL_CHROME,a2c,aa_index);
            if (night && r.gbuffer)
                prewarm_material_recipe(queue,scheduled,r,i,night_chrome,night_chrome,a2c,aa_index);
        }
        if (film && !r.blend) {
            prewarm_material_recipe(queue,scheduled,r,i,0,MAT_VARIANT_ROAD_FILM,a2c,aa_index);
            prewarm_material_recipe(queue,scheduled,r,i,MAT_VARIANT_RAIN_COVER,MAT_VARIANT_RAIN_COVER_FILM,a2c,aa_index);
            if (night && r.gbuffer)
                prewarm_material_recipe(queue,scheduled,r,i,MAT_VARIANT_RAIN_COVER | HL_RECEIVER,
                                         MAT_VARIANT_RAIN_COVER_FILM | HL_RECEIVER,a2c,aa_index);
        }
        // The raw prelit cards also arrive with an eight-byte tail on stream zero.
        if (x360_particles && r.gbuffer == GBUFFER_PRESERVE && r.blend && r.layouts[0].stride == 24 &&
            r.srcRGB == MTLBlendFactorSourceAlpha && r.dstRGB == MTLBlendFactorOneMinusSourceAlpha &&
            (r.fragment == 0x9095C4EB915DDCF8ull || r.fragment == 0xC9C9F2C04A3D9198ull)) {
            r.layouts[0].stride=32;
            prewarm_resolved_recipe(queue,scheduled,r,i,aa_index);
        }
    }
}

void pipeline_prewarm(dispatch_queue_t __strong queues[4], NSUInteger scene_samples) {
    scene_sample_count=scene_samples;
    if(!enabled()) return;
    // The F10 row can switch to any count the device advertises. An explicit
    // sample count in a recipe belongs to an offscreen target and stays fixed.
    uint32_t supported[3];
    uint32_t supported_count=render_msaa_levels(supported);
    scene_aa_samples[0]=(uint32_t)scene_samples;
    scene_aa_count=1;
    if (scene_samples>1) scene_aa_samples[scene_aa_count++]=1;
    for (uint32_t i=0; i<supported_count; ++i)
        if (supported[i]!=scene_samples) scene_aa_samples[scene_aa_count++]=supported[i];
    catalogue_jobs=dispatch_group_create();
    // Keep notifications pending until the full initial catalogue has been submitted.
    dispatch_group_enter(catalogue_jobs);
    for (unsigned i = 1; i < scene_aa_count; ++i) {
        alternate_aa_jobs[i] = dispatch_group_create();
        alternate_aa_recipes[i] = [NSMutableSet new];
    }
    prewarm_car_contact(queues[3]);
    NSMutableSet<NSData *> *scheduled=[NSMutableSet new];
    if (gbuffer_stage_function) {
        prewarm_base_subset(queues,scheduled,gbuffer_early_base,sizeof gbuffer_early_base / sizeof *gbuffer_early_base,0);
        prewarm_gbuffer(queues,scheduled);
        prewarm_base_subset(queues,scheduled,gbuffer_intro_base,sizeof gbuffer_intro_base / sizeof *gbuffer_intro_base,0);
        prewarm_base_subset(queues,scheduled,gbuffer_preserve_base,sizeof gbuffer_preserve_base / sizeof *gbuffer_preserve_base,GBUFFER_PRESERVE);
        prewarm_base_subset(queues,scheduled,gbuffer_surface_base,sizeof gbuffer_surface_base / sizeof *gbuffer_surface_base,GBUFFER_SURFACE);
    }
    prewarm_recipes(queues,scheduled,recipes,sizeof recipes / sizeof *recipes);
    for (size_t i=0; i<sizeof arrest_recipes / sizeof *arrest_recipes; ++i)
        if (gbuffer_stage_function || !arrest_recipes[i].gbuffer)
            prewarm_recipe(queues[i%4],scheduled,arrest_recipes[i],i);
    if (gbuffer_stage_function) {
        prewarm_scene_shells(queues,scheduled,recipes,sizeof recipes / sizeof *recipes);
        prewarm_grass_shells(queues,scheduled,0);
    }
    if (headlights_night_enabled()) {
        prewarm_recipes(queues, scheduled, beam_recipes, sizeof beam_recipes / sizeof *beam_recipes);
        prewarm_beam_grass(queues, scheduled);
        if (gbuffer_stage_function) {
            prewarm_scene_shells(queues, scheduled, beam_recipes, sizeof beam_recipes / sizeof *beam_recipes);
            prewarm_grass_shells(queues, scheduled, HL_RECEIVER);
        }
    }
    prewarm_float_scene_recipes(queues,scheduled);
    prewarm_setting_recipes(queues,scheduled,0);
    prewarm_race_states(queues,scheduled);
    NSUInteger initial_count = scheduled.count;
    for (unsigned i = 1; i < scene_aa_count; ++i) {
        prewarm_setting_recipes(queues,alternate_aa_recipes[i],i);
        [scheduled unionSet:alternate_aa_recipes[i]];
        alternate_aa_recipes[i] = nil;
    }
    if (diag_on) {
        diag_event("pipeline_prewarm: catalogue_scheduled=%lu initial=%lu",
                   (unsigned long)scheduled.count, (unsigned long)initial_count);
        uint64_t t0=host_ticks();
        dispatch_group_notify(catalogue_jobs,dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            diag_event("pipeline_prewarm: catalogue_done_ms=%.1f",(host_ticks()-t0)/1e6);
        });
    }
    dispatch_group_leave(catalogue_jobs);
    history_replay(queues,scheduled);
}

void pipeline_wait_for_aa(NSUInteger samples) {
    for (unsigned i = 1; i < scene_aa_count; ++i) {
        if (scene_aa_samples[i] != samples) continue;
        dispatch_group_t jobs = alternate_aa_jobs[i];
        if (jobs) dispatch_group_wait(jobs, DISPATCH_TIME_FOREVER);
        return;
    }
}

int pipeline_catalogue_ready(void) {
    if (!catalogue_jobs) return 1;
    if (dispatch_group_wait(catalogue_jobs, DISPATCH_TIME_NOW)) {
        if (diag_on && !catalogue_wait_start) catalogue_wait_start=host_ticks();
        return 0;
    }
    catalogue_jobs=nil;
    if (diag_on) diag_event("pipeline_prewarm: catalogue_wait_ms=%.3f phase=race",
                           catalogue_wait_start ? (host_ticks()-catalogue_wait_start)/1e6 : 0.0);
    catalogue_wait_start=0;
    return 1;
}
#else
#include "game_pipeline_prewarm.h"
#endif
void pipeline_loading_done(void) {
    frame_thread=pthread_self();
    __atomic_store_n(&loading,0,__ATOMIC_RELEASE);
    if(diag_on) {
        pthread_mutex_lock(&pipeline_cache_mu);
        NSUInteger ready=states.count;
        pthread_mutex_unlock(&pipeline_cache_mu);
        last_tick=host_ticks();
        diag_event("pipeline_prewarm: ready=%lu enabled=%d",(unsigned long)ready,enabled());
    }
}
void pipeline_diag_tick(void) {
    if(!diag_on) return;
    uint64_t now=host_ticks(); if(now-last_tick<1000000000ull)return;
    uint64_t builds=__atomic_load_n(&frame_builds,__ATOMIC_RELAXED),known=__atomic_load_n(&known_builds,__ATOMIC_RELAXED);
    diag_event("pipeline_frame: builds=%llu known=%llu total=%llu known_total=%llu",(unsigned long long)(builds-last_builds),(unsigned long long)(known-last_known),(unsigned long long)builds,(unsigned long long)known);
    diag_event("pipeline_library: frame_sync=%llu",(unsigned long long)__atomic_load_n(&frame_library_compiles,__ATOMIC_RELAXED));
    last_builds=builds; last_known=known; last_tick=now;
}

void pipeline_frame_stats(unsigned long long *count, unsigned long long *ns) {
    *count=__atomic_load_n(&frame_builds,__ATOMIC_RELAXED); *ns=__atomic_load_n(&frame_ns,__ATOMIC_RELAXED);
}
