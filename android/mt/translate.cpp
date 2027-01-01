#include <jni.h>
#include <sys/auxv.h>
#include <asm/hwcap.h>
#include <string>
#include <memory>
#include <vector>
#include <mutex>
#include <cmath>
#include "llama.h"
#include "fpdfview.h"
#include "fpdf_edit.h"
#include "fpdf_text.h"

#define JNI(name, result) extern "C" JNIEXPORT result JNICALL Java_sale_myteam_android_PocketMT_##name

namespace {
struct Engine {
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
    ~Engine() { if(ctx) llama_free(ctx); if(model) llama_model_free(model); }
};
std::once_flag backend, pdfium;
std::mutex pdfLock;
}
JNI(supported, jboolean)(JNIEnv *,jclass) {
    return (getauxval(AT_HWCAP) & HWCAP_ASIMDDP) != 0;
}
JNI(open, jlong)(JNIEnv *env, jclass, jstring file) {
    try {
        std::call_once(backend, [] { llama_backend_init(); });
        auto mt = std::make_unique<Engine>();
        auto p = llama_model_default_params();
        p.n_gpu_layers = 0;
        const char *path = env->GetStringUTFChars(file,nullptr);
        if(!path) return 0;
        mt->model = llama_model_load_from_file(path,p);
        env->ReleaseStringUTFChars(file,path);
        if(!mt->model) return 0;
        auto c = llama_context_default_params();
        c.n_ctx = 1536;
        c.n_batch = 512;
        c.n_ubatch = 128;
        c.n_threads = c.n_threads_batch = 4;
        mt->ctx = llama_init_from_model(mt->model,c);
        if(!mt->ctx) return 0;
        return reinterpret_cast<jlong>(mt.release());
    } catch(...) { return 0; }
}
JNI(close, void)(JNIEnv *,jclass,jlong handle) { delete reinterpret_cast<Engine *>(handle); }

// Use the literal Hy-MT2 chat template, with user text tokenized separately as data.
JNI(run, jbyteArray)(JNIEnv *env,jclass,jlong handle,jbyteArray data,jobject stop) {
    try {
        auto mt = reinterpret_cast<Engine *>(handle);
        if(!mt || env->GetArrayLength(data)>5000) return nullptr;
        auto vocab = llama_model_get_vocab(mt->model);
        std::string input(env->GetArrayLength(data),0);
        env->GetByteArrayRegion(data,0,input.size(),reinterpret_cast<jbyte *>(input.data()));
        std::vector<llama_token> ids(510);
        int count=0;
        auto append=[&](const std::string &s, bool special) {
            int n = llama_tokenize(vocab,s.data(),s.size(),ids.data()+count,ids.size()-count,false,special);
            if(n<=0) return false;
            count+=n;
            return true;
        };
        if(!append("<｜hy_begin▁of▁sentence｜><｜hy_User｜>",true) ||
           !append(input,false) ||
           !append("<｜hy_Assistant｜>",true)) return nullptr;
        llama_memory_clear(llama_get_memory(mt->ctx),true);
        if(llama_decode(mt->ctx,llama_batch_get_one(ids.data(),count))!=0) return nullptr;
        std::unique_ptr<llama_sampler,decltype(&llama_sampler_free)> sampler(llama_sampler_init_greedy(), llama_sampler_free);
        auto cancelled=env->GetMethodID(env->GetObjectClass(stop),"get","()Z");
        std::string answer;
        for(int i=0;i<std::min(980,count*3+16);i++){
            if(env->CallBooleanMethod(stop,cancelled)) return nullptr;
            auto token=llama_sampler_sample(sampler.get(),mt->ctx,-1);
            if(llama_vocab_is_eog(vocab,token)){
                auto out=env->NewByteArray(answer.size());
                if(out) env->SetByteArrayRegion(out,0,answer.size(),reinterpret_cast<const jbyte *>(answer.data()));
                return out;
            }
            char buf[512];
            int size=llama_token_to_piece(vocab,token,buf,sizeof(buf),0,false);
            if(size<0 || size>int(sizeof(buf))) return nullptr;
            answer.append(buf,size);
            if(llama_decode(mt->ctx,llama_batch_get_one(&token,1))!=0) return nullptr;
        }
    } catch(...) {}
    return nullptr;
}

// PDFium's text layer, converted to the same top-left coordinates as PdfRenderer.
JNI(glyphs, jfloatArray)(JNIEnv *env,jclass,jbyteArray source,jint index) {
    std::lock_guard<std::mutex> lock(pdfLock);
    std::call_once(pdfium, [] { FPDF_InitLibrary(); });
    const int len=env->GetArrayLength(source);
    auto data=env->GetByteArrayElements(source,nullptr);
    if(!data) return nullptr;
    auto doc=FPDF_LoadMemDocument(data,len,nullptr);
    auto page=doc?FPDF_LoadPage(doc,index):nullptr;
    auto text=page&&!FPDFPage_GetRotation(page)?FPDFText_LoadPage(page):nullptr;
    std::vector<jfloat> items;
    if(text) {
        const int n=FPDFText_CountChars(text);
        if(n>0 && n<40000) {
            const int w=std::round(100*FPDF_GetPageWidthF(page)),h=std::round(100*FPDF_GetPageHeightF(page));
            for(int i=0;i<n;i++) {
                auto code=FPDFText_GetUnicode(text,i);
                double left,right,bottom,top;
                if(code==10||code==13||code==32) {
                    items.insert(items.end(),{float(code),0,0,0,0});continue;
                }
                if(code<32||code>0x10ffff||std::abs(FPDFText_GetCharAngle(text,i))>0.05 ||
                   !FPDFText_GetCharBox(text,i,&left,&right,&bottom,&top)) continue;
                int x,y,r,b;
                if(!FPDF_PageToDevice(page,0,0,w,h,0,left,top,&x,&y) ||
                   !FPDF_PageToDevice(page,0,0,w,h,0,right,bottom,&r,&b)) continue;
                if(x>=0&&y>=0&&r<=w&&b<=h&&r>x&&b>y) items.insert(items.end(),{float(code),x*.01f,y*.01f,r*.01f,b*.01f});
            }
        }
        FPDFText_ClosePage(text);
    }
    if(page) FPDF_ClosePage(page);
    if(doc) FPDF_CloseDocument(doc);
    env->ReleaseByteArrayElements(source,data,JNI_ABORT);
    auto result=env->NewFloatArray(items.size());
    if(result&&!items.empty()) env->SetFloatArrayRegion(result,0,items.size(),items.data());
    return result;
}
