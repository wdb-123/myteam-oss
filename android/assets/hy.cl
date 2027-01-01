// AngelSlim STQ1_0 packs four stride-16 ternary coefficients per group.
// FFN gate projection: 6144 outputs, 2048 channels, eight 42-byte blocks per row.
__constant uchar book[32]={
    0xA9, 0x89, 0x29, 0x09, 0xA6, 0x86, 0x26, 0x06,
    0x9A, 0x92, 0x1A, 0x12, 0x6A, 0x62, 0x4A, 0x42,
    0x01, 0x21, 0x81, 0xA1, 0x04, 0x24, 0x84, 0xA4,
    0x10, 0x18, 0x90, 0x98, 0x40, 0x48, 0x60, 0x68,
};
inline uint decode(__global const uchar *p,uint g){
    return book[((p[g>>1]>>((g&1)*4))&15) | (((p[32+(g>>3)]>>(g&7))&1)<<4)];
}
inline void store_sum(__local float *tmp,float v,__global float *y){
    uint lane=get_local_id(0);
    tmp[lane]=v;barrier(CLK_LOCAL_MEM_FENCE);
    for(uint h=32;h;h>>=1){
        if(lane<h)tmp[lane]+=tmp[lane+h];
        barrier(CLK_LOCAL_MEM_FENCE);
    }
    if(!lane)y[get_group_id(0)]=tmp[0];
}
// Optional 2-bit layout: 512 code bytes followed by 8 fp16 scales per row.
__kernel __attribute__((reqd_work_group_size(64,1,1))) void packed2(__global const uchar *w,__global const float *x,__global float *y){
    uint g=get_local_id(0),row=get_group_id(0);
    __global const uchar *p=w+row*528;
    __local float tmp[64];
    float s=0;
    #pragma unroll
    for(uint b=0;b<8;b++){
        int t=p[64*b+g];
        float4 a=convert_float4(((int4)(t,t>>2,t>>4,t>>6)&3)-1);
        uint i=b*256+(g>>4)*64+(g&15);
        s=mad(dot(a,(float4)(x[i],x[i+16],x[i+32],x[i+48])),vload_half(b,(__global const half*)(p+512)),s);
    }
    store_sum(tmp,s,y);
}

// One lane writes two disjoint Q4 byte pairs. The gate additionally feeds packed2.
__kernel void expand(__global const uchar *src, __global uchar *dst,
                     __global uchar *packed, int gate) {
    uint tid=get_global_id(0), b=tid>>6, g=tid&63;
    __global const uchar *p=src+42*b;
    uchar t=decode(p,g);
    uint off=b*144+36*(g>>4)+2+(g&15);
    dst[off]=((t&3)+7)|((((t>>2)&3)+7)<<4);
    dst[off+18]=(((t>>4)&3)+7)|(((t>>6)+7)<<4);
    if(g<16)dst[b*144+18*(g>>1)+(g&1)]=p[40+(g&1)];
    if(gate){
        uint base=(b>>3)*528;
        packed[base+(b&7)*64+g]=t;
        if(g<2)packed[base+512+(b&7)*2+g]=p[40+g];
    }
}
