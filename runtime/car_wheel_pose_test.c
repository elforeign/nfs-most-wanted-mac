// The wheels that cast ray traced shadows stand where the game draws them. One number per tyre: the distance on the
// road from the drawn tyre's contact point to where the shadow of the casting tyre starts, noon sun, in cm.
// Traced from a parked car with larger tyres than its chassis (race 15.1.1), in the car's frame. `drawn` is the contact
// point under the matrix the game handed to RenderPart; the connection's track reads zero once the game has drawn the
// car in that frame, so both states are cast. Limit 2 cm: at most 0.6 cm.
// -DCAR_WHEEL_POSE_TEST_PHYSICS casts from the connection's matrices as they are: 23 and 25 cm outside the left tyres,
// 68 to 89 cm off all four (under the middle of the car) when the track reads zero; exits 1.
#include "car_wheel_pose.h"
#include <stdio.h>

typedef struct { float height, drawn[3]; } Wheel;
static const Wheel wheels[4] = {                 // front left, front right, rear right, rear left
    {.2213f, {1.4691f, .7843f,-.1235f}}, {.2215f, {1.4692f,-.7851f,-.1234f}},
    {.1974f, {-1.2608f,-.7804f,-.1508f}}, {.1972f, {-1.2607f, .7800f,-.1510f}},
};
static const float middle = .1197f, reach = .3199f;   // the wheel model: centre of its tread, tyre radius
static const float sun[3] = {.0061f,.4866f,.8736f};   // toward the light

int main(void) {
    int failures = 0;
    for (int track = 0; track < 2; ++track) for (unsigned w = 0; w < 4; ++w) {
        int rear = w > 1;
        float side = w == 0 || w == 3 ? 1.f : -1.f, centre = side*(rear ? .93f : .91f), spin = .5f*w;
        const float *drawn = wheels[w].drawn;
        float connection[16] = {cosf(spin),0,sinf(spin),0, 0,1,0,0, -sinf(spin),0,cosf(spin),0,
                                drawn[0],track ? centre : 0,wheels[w].height,1};
        CarWheelPose p = {.radius=rear ? 1.11822f : 1.08716f, .width=rear ? 1.25211f : 1.04684f, .centre=-centre,
                          .half=rear ? .20155f : .12750f, .camber=rear ? 0 : .22f};
        float cast[16];
#ifdef CAR_WHEEL_POSE_TEST_PHYSICS
        (void)p; memcpy(cast,connection,sizeof cast);
#else
        car_wheel_pose(cast,connection,&p,w,0);
#endif
        float radius = reach*sqrtf(cast[0]*cast[0]+cast[1]*cast[1]+cast[2]*cast[2]);
        float rise = middle*cast[6]+cast[14]-radius-drawn[2];
        float x = middle*cast[4]+cast[12]-sun[0]/sun[2]*rise-drawn[0];
        float y = middle*cast[5]+cast[13]-sun[1]/sun[2]*rise-drawn[1];
        float gap = 100*sqrtf(x*x+y*y);
        printf("track %s, tyre %u: shadow starts %.1f cm from the contact point\n",track ? "set" : "cleared",w,gap);
        failures += !(gap <= 2.f);
    }
    return failures != 0;
}
