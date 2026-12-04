#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <stdint.h>
#include <string.h>
#include <pthread.h>
extern void lp_swipe(int32_t direction);
typedef int (*FrameCallback)(void *, void *, int, double, int);
static void *library;
static CFArrayRef devices;
static void (*reg)(void *,FrameCallback);
static void (*unreg)(void *,FrameCallback);
static void (*start)(void *,int);
static void (*stop)(void *);
static pthread_mutex_t lock=PTHREAD_MUTEX_INITIALIZER;
static void *active;
static float gestureStartX,gestureStartY;
static double t0, lastFour;
static float threshold=.085f;
void lp_set_sensitivity(double value){pthread_mutex_lock(&lock); if(value<0)value=0;if(value>1)value=1;threshold=(float)(.14-.11*value);pthread_mutex_unlock(&lock);}
static int tracking,fired;
static int callback(void *device,void *raw,int count,double timestamp,int frame){
    (void)frame;
    pthread_mutex_lock(&lock);
    if(count!=4 || !raw){
        int release=(active==device && count==0 && fired);
        if(active==device && (count==0 || (!fired && (count<3 || count>4 || timestamp-lastFour>.12)))){tracking=0;fired=0;active=NULL;}
        pthread_mutex_unlock(&lock);if(release)lp_swipe(2);return 0;
    }
    if(active && active!=device){pthread_mutex_unlock(&lock);return 0;}
    float x=0,y=0;
    // Private ABI: 96-byte contact, normalized x/y at offsets 32/36.
    for(int i=0;i<4;i++){float a,b;memcpy(&a,(char*)raw+96*i+32,4);memcpy(&b,(char*)raw+96*i+36,4);if(!isfinite(a)||!isfinite(b)||a<-.1||a>1.1||b<-.1||b>1.1){tracking=0;pthread_mutex_unlock(&lock);return 0;}x+=a/4;y+=b/4;}
    if(active==device && timestamp-lastFour>.35){tracking=0;fired=0;}
    lastFour=timestamp;
    if(!tracking){active=device;tracking=1;fired=0;gestureStartX=x;gestureStartY=y;t0=timestamp;}
    int dir=0;float dx=x-gestureStartX,dy=y-gestureStartY;
    if(!fired && timestamp-t0<2.0 && fabsf(dy)>threshold && fabsf(dy)>fabsf(dx)*1.45f){fired=1;dir=dy>0?1:-1;}
    pthread_mutex_unlock(&lock);if(dir)lp_swipe(dir);return 0;
}
int32_t lp_start(void){
    if(devices)return 1;
    library=dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",RTLD_LAZY|RTLD_LOCAL);
    if(!library)return 0;
    CFArrayRef (*list)(void)=dlsym(library,"MTDeviceCreateList");
    reg=dlsym(library,"MTRegisterContactFrameCallback");unreg=dlsym(library,"MTUnregisterContactFrameCallback");start=dlsym(library,"MTDeviceStart");stop=dlsym(library,"MTDeviceStop");
    if(!list||!reg||!unreg||!start||!stop)return 0;
    devices=list();if(!devices)return 0;
    CFIndex n=CFArrayGetCount(devices);for(CFIndex i=0;i<n;i++){void *d=(void*)CFArrayGetValueAtIndex(devices,i);reg(d,callback);start(d,0);}return n>0;
}
void lp_stop(void){if(!devices)return;for(CFIndex i=0;i<CFArrayGetCount(devices);i++){void*d=(void*)CFArrayGetValueAtIndex(devices,i);stop(d);unreg(d,callback);}CFRelease(devices);devices=NULL;pthread_mutex_lock(&lock);active=NULL;tracking=0;fired=0;pthread_mutex_unlock(&lock);}
