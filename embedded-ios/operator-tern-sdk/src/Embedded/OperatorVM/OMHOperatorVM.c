#include "OMHOperatorVM.h"
#include <stdlib.h>
#include <string.h>
#include "default64mbdtc.h"
#define RAM (64u * 1024u * 1024u)
#define INPUT 2048u
#define OUTPUT 32768u
// mini-rv32ima decodes the ISA. It gets ordinary scratch bytes, never the
// application address space or a host syscall adaptor. The only guest devices
// are UART, virtual interrupt timer, and a stop-only power switch.
static uint32_t devread(OMHOperatorVM*, uint32_t);
static int devwrite(OMHOperatorVM*, uint32_t, uint32_t);
static uint32_t load4(const uint8_t *p) { uint32_t x; memcpy(&x,p,4); return x; }
static uint16_t load2(const uint8_t *p) { uint16_t x; memcpy(&x,p,2); return x; }
static void store4(uint8_t *p,uint32_t x) { memcpy(p,&x,4); }
static void store2(uint8_t *p,uint16_t x) { memcpy(p,&x,2); }
#define MINIRV32_CUSTOM_MEMORY_BUS
#define MINIRV32_STORE4(o,v) store4(image+(o),(v))
#define MINIRV32_STORE2(o,v) store2(image+(o),(uint16_t)(v))
#define MINIRV32_STORE1(o,v) (image[(o)]=(uint8_t)(v))
#define MINIRV32_LOAD4(o) load4(image+(o))
#define MINIRV32_LOAD2(o) load2(image+(o))
#define MINIRV32_LOAD1(o) image[(o)]
#define MINIRV32_LOAD1_SIGNED(o) ((int8_t)image[(o)])
#define MINIRV32_LOAD2_SIGNED(o) ((int16_t)load2(image+(o)))
#define MINIRV32_STEPPROTO static int32_t oneStep(struct MiniRV32IMAState *state,uint8_t *image, uint32_t elapsedUs,int count, OMHOperatorVM *vm)
#define MINI_RV32_RAM_SIZE RAM
#define MINIRV32_IMPLEMENTATION
#define MINIRV32_HANDLE_MEM_LOAD_CONTROL(a,v) (v)=devread(vm,(a))
#define MINIRV32_HANDLE_MEM_STORE_CONTROL(a,v) if(devwrite(vm,(a),(v))) return 2
#include "mini-rv32ima.h"

struct OMHOperatorVM {
    struct MiniRV32IMAState core; // deliberately outside guest RAM
    uint8_t *ram;
    uint8_t input[INPUT], output[OUTPUT];
    uint32_t inHead, inSize, outHead, outSize;
    int stopped;
};
static uint32_t devread(OMHOperatorVM *v,uint32_t a) {
    if (a==0x10000005u) return 0x60u | !!v->inSize;
    if (a==0x10000000u && v->inSize) {
        uint8_t c = v->input[v->inHead]; v->inHead=(v->inHead+1)%INPUT; v->inSize--; return c;
    }
    if(a==0x1100bffcu) return v->core.timerh;
    if(a==0x1100bff8u) return v->core.timerl;
    return 0;
}
static int devwrite(OMHOperatorVM *v,uint32_t a,uint32_t val) {
    if(a==0x10000000u){
        if(v->outSize==OUTPUT){v->outHead=(v->outHead+1)%OUTPUT; v->outSize--;}
        v->output[(v->outHead+v->outSize++)%OUTPUT]=(uint8_t)val;
    } else if(a==0x11004004u) v->core.timermatchh=val;
    else if(a==0x11004000u) v->core.timermatchl=val;
    else if(a==0x11100000u && (val==0x5555u || val==0x7777u)){v->stopped=1;return 1;}
    return 0;
}
OMHOperatorVM *omh_console_new(const uint8_t *img,size_t n) {
    if(!img || n < 262144 || n > 24u * 1024u * 1024u) return NULL;
    OMHOperatorVM *v=calloc(1,sizeof(*v)); if(!v) return NULL;
    if(!(v->ram=calloc(1,RAM))){free(v);return NULL;}
    memcpy(v->ram,img,n);
    // DTB advertises 0x03ffc000 RAM; use the reserved top range for it.
    uint32_t dtb=RAM-16384; memcpy(v->ram+dtb,default64mbdtb,sizeof(default64mbdtb));
    v->core.pc=0x80000000u; v->core.regs[11]=0x80000000u+dtb; v->core.extraflags=3; return v;
}
int omh_console_step(OMHOperatorVM *v,uint32_t us) {
    if(!v || v->stopped) return 2;
    int r=oneStep(&v->core,v->ram,us>50000?50000:us,32768,v);
    return v->stopped?2:r;
}
int omh_console_send(OMHOperatorVM *v,const uint8_t *in,size_t n) {
    if(!v || v->stopped || !in || !n || n>INPUT-v->inSize) return 0;
    for(size_t i=0;i<n;i++)v->input[(v->inHead+v->inSize++)%INPUT]=in[i];
    return 1;
}
size_t omh_console_receive(OMHOperatorVM *v,uint8_t *out,size_t n) {
    if(!v || !out) return 0;
    if(n>v->outSize)n=v->outSize;
    for(size_t i=0;i<n;i++) out[i]=v->output[(v->outHead+i)%OUTPUT];
    v->outHead=(v->outHead+n)%OUTPUT; v->outSize-=(uint32_t)n; return n;
}
void omh_console_free(OMHOperatorVM *v) {if(v){free(v->ram);free(v);}}
