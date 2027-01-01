// Android arm64. Single owner on OfflinePaper's serial worker.
#include <jni.h>
#include <llama.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>
#include <android/log.h>
#define JNI(fn,ty) JNIEXPORT ty JNICALL Java_sale_myteam_android_HyEngine_##fn
#define LOG(...) __android_log_print(4,"MyteamMT",__VA_ARGS__)
typedef unsigned char u8;
typedef unsigned int uint;
typedef unsigned long ulong;
typedef void *obj;
#define M 6144
#define K 2048
#define CL(name,r,...) static r (*name)(__VA_ARGS__)
CL(clGetPlatformIDs,int,uint,obj*,uint*);
CL(clGetDeviceIDs,int,obj,ulong,uint,obj*,uint*);
CL(clCreateContext,obj,void*,uint,obj*,void*,void*,int*);
CL(clCreateCommandQueue,obj,obj,obj,ulong,int*);
CL(clCreateProgramWithSource,obj,obj,uint,const char**,size_t*,int*);
CL(clBuildProgram,int,obj,uint,obj*,const char*,void*,void*);
CL(clCreateKernel,obj,obj,const char*,int*);
CL(clSetKernelArg,int,obj,uint,size_t,const void*);
CL(clCreateBuffer,obj,obj,ulong,size_t,void*,int*);
CL(clEnqueueNDRangeKernel,int,obj,obj,uint,const size_t*,const size_t*,const size_t*,uint,obj*,obj*);
CL(clEnqueueReadBuffer,int,obj,obj,uint,size_t,size_t,void*,uint,obj*,obj*);
CL(clEnqueueWriteBuffer,int,obj,obj,uint,size_t,size_t,const void*,uint,obj*,obj*);
CL(clReleaseKernel,int,obj);
CL(clReleaseProgram,int,obj);
CL(clReleaseCommandQueue,int,obj);
CL(clReleaseContext,int,obj);
CL(clReleaseMemObject,int,obj);
static obj driver,context,queue,program,expand,gate,input,output,packed,xbuf,ybuf;
#define CHECK(expr) do{if((expr)!=0)return 0;}while(0)
#define MAX_BLOCKS (M*K/256)
JNI(endPack,void)(JNIEnv *env,jclass cls){
    obj *buffers[]={&input,&output,&packed,&xbuf,&ybuf};
    for(int i=0;i<5;i++)if(*buffers[i]){clReleaseMemObject(*buffers[i]);*buffers[i]=NULL;}
    if(expand){clReleaseKernel(expand);expand=NULL;}
    if(gate){clReleaseKernel(gate);gate=NULL;}
    if(program){clReleaseProgram(program);program=NULL;}
    if(queue){clReleaseCommandQueue(queue);queue=NULL;}
    if(context){clReleaseContext(context);context=NULL;}
    if(driver){dlclose(driver);driver=NULL;}
}
JNI(beginPack,jboolean)(JNIEnv *env,jclass cls,jstring source){
    driver=dlopen("libOpenCL.so",RTLD_NOW);
    if(!driver)return 0;
#define IMPORT(name) if(!(name=dlsym(driver,#name)))return 0
    IMPORT(clGetPlatformIDs);IMPORT(clGetDeviceIDs);IMPORT(clCreateContext);
    IMPORT(clCreateCommandQueue);IMPORT(clCreateProgramWithSource);IMPORT(clBuildProgram);
    IMPORT(clCreateKernel);IMPORT(clSetKernelArg);IMPORT(clCreateBuffer);
    IMPORT(clEnqueueNDRangeKernel);IMPORT(clEnqueueReadBuffer);IMPORT(clEnqueueWriteBuffer);
    IMPORT(clReleaseMemObject);IMPORT(clReleaseKernel);IMPORT(clReleaseProgram);
    IMPORT(clReleaseCommandQueue);IMPORT(clReleaseContext);
    obj platform,dev;int err;
    CHECK(clGetPlatformIDs(1,&platform,NULL));
    CHECK(clGetDeviceIDs(platform,4,1,&dev,NULL));
    context=clCreateContext(NULL,1,&dev,NULL,NULL,&err);CHECK(err);
    queue=clCreateCommandQueue(context,dev,0,&err);CHECK(err);
    const char *code=(*env)->GetStringUTFChars(env,source,NULL);
    if(!code)return 0;
    program=clCreateProgramWithSource(context,1,&code,NULL,&err);
    (*env)->ReleaseStringUTFChars(env,source,code);CHECK(err);
    CHECK(clBuildProgram(program,1,&dev,"-cl-std=CL2.0",NULL,NULL));
    expand=clCreateKernel(program,"expand",&err);CHECK(err);
    gate=clCreateKernel(program,"packed2",&err);CHECK(err);
    input=clCreateBuffer(context,4,MAX_BLOCKS*42,NULL,&err);CHECK(err);
    output=clCreateBuffer(context,2,MAX_BLOCKS*144,NULL,&err);CHECK(err);
    packed=clCreateBuffer(context,1,M*528,NULL,&err);CHECK(err);
    xbuf=clCreateBuffer(context,4,K*4,NULL,&err);CHECK(err);
    ybuf=clCreateBuffer(context,2,M*4,NULL,&err);CHECK(err);
    obj args[]={input,output,packed,packed,xbuf,ybuf};
    for(int i=0;i<6;i++)CHECK(clSetKernelArg(i<3?expand:gate,i%3,sizeof(obj),&args[i]));
    return 1;
}
// Check the GPU layout against a projection decoded independently from the Q4 file.
static int validate(const u8 *weights){
    float x[K],y[M];uint seed=123;
    for(int j=0;j<K;j++){seed=1664525u*seed+1013904223u;x[j]=((int)(seed>>8)-8388608)*(1.f/8388608);}
    CHECK(clEnqueueWriteBuffer(queue,xbuf,1,0,sizeof(x),x,0,NULL,NULL));
    size_t global=M*64,local=64;
    CHECK(clEnqueueNDRangeKernel(queue,gate,1,NULL,&global,&local,0,NULL,NULL));
    CHECK(clEnqueueReadBuffer(queue,ybuf,1,0,sizeof(y),y,0,NULL,NULL));
    for(int i=0;i<M;i++){
        double sum=0;
        for(int j=0;j<K;j++){
            const u8 *p=weights+(i*K/32+j/32)*18;
            __fp16 d;memcpy(&d,p,2);
            int q=((p[2+j%16]>>(4*((j/16)&1)))&15)-8;
            sum+=(double)x[j]*q*(float)d;
        }
        if(!(__builtin_fabs(sum-y[i])<0.00005))return 0;
    }
    LOG("packed2 checked 6144/6144");
    return 1;
}
static const uint8_t cb[32]={
    0xA9, 0x89, 0x29, 0x09, 0xA6, 0x86, 0x26, 0x06,
    0x9A, 0x92, 0x1A, 0x12, 0x6A, 0x62, 0x4A, 0x42,
    0x01, 0x21, 0x81, 0xA1, 0x04, 0x24, 0x84, 0xA4,
    0x10, 0x18, 0x90, 0x98, 0x40, 0x48, 0x60, 0x68,
};
void q4(uint8_t *in, uint8_t *out, size_t num) {
 for(size_t z=0;z<num;z++,in+=42,out+=144){
   for(int i=0;i<8;i++){out[18*i]=in[40];out[18*i+1]=in[41];}
   for(int g=0;g<64;g++){
    unsigned k=((in[g/2]>>(4*(g%2)))&15)|(((in[32+g/8]>>(g%8))&1)<<4);
    uint8_t q=cb[k],*p=out+36*(g/16)+2+(g%16);
    p[0]=((q&3)+7) | ((((q>>2)&3)+7)<<4);
    p[18]=(((q>>4)&3)+7) | (((q>>6)+7)<<4);
   }
 }
}
JNI(convert,jboolean)(JNIEnv *env,jclass cls,jobject src,jobject dst,jint blocks,jboolean gpu,jboolean test){
    if(blocks<=0||blocks>MAX_BLOCKS||(test&&blocks!=MAX_BLOCKS)||
        (*env)->GetDirectBufferCapacity(env,src)<blocks*42||(*env)->GetDirectBufferCapacity(env,dst)<blocks*144)return 0;
    u8 *a=(*env)->GetDirectBufferAddress(env,src),*b=(*env)->GetDirectBufferAddress(env,dst);
    if(!a||!b)return 0;
    if(!gpu){q4(a,b,blocks);return 1;}
    int flag=test;
    size_t global=blocks*64,local=64;
    CHECK(clSetKernelArg(expand,3,sizeof(flag),&flag));
    CHECK(clEnqueueWriteBuffer(queue,input,1,0,blocks*42,a,0,NULL,NULL));
    CHECK(clEnqueueNDRangeKernel(queue,expand,1,NULL,&global,&local,0,NULL,NULL));
    CHECK(clEnqueueReadBuffer(queue,output,1,0,blocks*144,b,0,NULL,NULL));
    return !test||validate(b);
}

#define LANES 13
#define LIMIT 768
typedef struct {
    struct llama_model *model;
    struct llama_context *ctx;
    struct llama_sampler *sam;
    struct llama_batch bat;
} Engine;
static void destroy(Engine *e){
    if(e->sam)llama_sampler_free(e->sam);
    if(e->bat.token)llama_batch_free(e->bat);
    if(e->ctx)llama_free(e->ctx);
    if(e->model)llama_model_free(e->model);
    free(e);
}
JNI(release,void)(JNIEnv *env,jclass cls,jlong handle){if(handle)destroy((Engine*)handle);}
JNI(open,jlong)(JNIEnv *env,jclass cls,jstring path,jstring libdir,jboolean npu){
    static int initialized=0;
    if(!initialized){
        const char *libs=(*env)->GetStringUTFChars(env,libdir,NULL);
        if(!libs)return 0;
        setenv("ADSP_LIBRARY_PATH",libs,1);
        (*env)->ReleaseStringUTFChars(env,libdir,libs);
        llama_backend_init();initialized=1;
    }
    ggml_backend_dev_t devices[]={NULL,NULL};
    if(npu){
        for(size_t i=0;i<ggml_backend_dev_count();i++){
            ggml_backend_dev_t d=ggml_backend_dev_get(i);
            if(!strcmp(ggml_backend_dev_name(d),"HTP0"))devices[0]=d;
        }
        if(!devices[0])return 0;
    }
    Engine *e=calloc(1,sizeof(*e));if(!e)return 0;
    struct llama_model_params p=llama_model_default_params();
    p.devices=devices;p.n_gpu_layers=npu?99:0;
    const char *file=(*env)->GetStringUTFChars(env,path,NULL);
    if(!file){free(e);return 0;}
    e->model=llama_model_load_from_file(file,p);
    (*env)->ReleaseStringUTFChars(env,path,file);
    if(!e->model){destroy(e);return 0;}
    struct llama_context_params c=llama_context_default_params();
    c.n_seq_max=LANES;c.n_ctx=LIMIT*LANES;c.n_threads=c.n_threads_batch=4;c.n_batch=512;c.n_ubatch=128;
    e->ctx=llama_init_from_model(e->model,c);
    if(!e->ctx){destroy(e);return 0;}
    e->bat=llama_batch_init(512,0,1);
    e->sam=llama_sampler_init_greedy();
    if(!e->bat.token||!e->sam){destroy(e);return 0;}
    LOG("loaded %s lanes=%d",npu?"HTP0":"CPU",LANES);
    return (jlong)e;
}
static int cancelled(JNIEnv *env,jobject flag,jmethodID get){
    return (*env)->CallBooleanMethod(env,flag,get)||(*env)->ExceptionCheck(env);
}
// Java passes standard UTF-8 (not JNI modified UTF-8). Emit only completed sequences.
JNI(infer,jobjectArray)(JNIEnv *env,jclass cls,jlong handle,jobjectArray src,jobject flag){
    Engine *e=(Engine*)handle;
    int m=(*env)->GetArrayLength(env,src);
    if(!e||m<1||m>LANES)return NULL;
    jmethodID get=(*env)->GetMethodID(env,(*env)->GetObjectClass(env,flag),"get","()Z");
    jobjectArray result=(*env)->NewObjectArray(env,m,(*env)->FindClass(env,"[B"),NULL);
    if(!get||!result)return NULL;
    struct llama_batch bat=e->bat;
    const struct llama_vocab *voc=llama_model_get_vocab(e->model);
    int cnt[LANES]={0},len[LANES]={0},done[LANES]={0},tok[LANES]={0},slots[LANES];
    char (*outputs)[16384]=calloc(m,16384);
    if(!outputs)return NULL;
    llama_memory_clear(llama_get_memory(e->ctx),true);
    for(int l=0;l<m;l++){
        if(cancelled(env,flag,get))goto abort;
        jbyteArray data=(*env)->GetObjectArrayElement(env,src,l);
        char body[8193];int bytes=(*env)->GetArrayLength(env,data);
        if(bytes<=0||bytes>8192)goto abort;
        (*env)->GetByteArrayRegion(env,data,0,bytes,(jbyte*)body);body[bytes]=0;
        const char *parts[]={"<｜hy_begin▁of▁sentence｜><｜hy_User｜>",body,"<｜hy_Assistant｜>"};
        for(int b=0;b<3;b++){
            int n=llama_tokenize(voc,parts[b],strlen(parts[b]),bat.token+cnt[l],510-cnt[l],false,b!=1);
            if(n<=0)goto abort;
            cnt[l]+=n;
        }
        bat.n_tokens=cnt[l];
        for(int i=0;i<bat.n_tokens;i++){
            bat.pos[i]=i;bat.n_seq_id[i]=1;bat.seq_id[i][0]=l;bat.logits[i]=(i+1==cnt[l]);
        }
        if(llama_decode(e->ctx,bat))goto abort;
        tok[l]=llama_sampler_sample(e->sam,e->ctx,-1);
    }
    for(int i=0;;i++){
        if(cancelled(env,flag,get))goto abort;
        bat.n_tokens=0;
        for(int l=0;l<m;l++){
            if(done[l])continue;
            if(llama_vocab_is_eog(voc,tok[l])){
                done[l]=1;
                if(!len[l])continue;
                jbyteArray text=(*env)->NewByteArray(env,len[l]);
                if(!text)goto abort;
                (*env)->SetByteArrayRegion(env,text,0,len[l],(jbyte*)outputs[l]);
                (*env)->SetObjectArrayElement(env,result,l,text);
                continue;
            }
            if(i>=cnt[l]*3+16||cnt[l]+i>=LIMIT-1){done[l]=1;continue;}
            int size=llama_token_to_piece(voc,tok[l],outputs[l]+len[l],16384-len[l],0,false);
            if(size<0)goto abort;
            len[l]+=size;
            int b=bat.n_tokens++;
            slots[b]=l;bat.token[b]=tok[l];bat.pos[b]=cnt[l]+i;bat.seq_id[b][0]=l;
            bat.n_seq_id[b]=1;bat.logits[b]=1;
        }
        if(!bat.n_tokens)break;
        if(llama_decode(e->ctx,bat))goto abort;
        for(int b=0;b<bat.n_tokens;b++)tok[slots[b]]=llama_sampler_sample(e->sam,e->ctx,b);
    }
    free(outputs);return result;
abort:
    free(outputs);return NULL;
}
