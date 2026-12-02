#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
extern char **environ;
static unsigned long long ns(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return (unsigned long long)t.tv_sec * 1000000000 + t.tv_nsec;
}
static void rec(const char *kind, int pid, unsigned long long a, unsigned long long b, const char *detail) {
    const char *file=getenv("HOSTCOST_LOG");
    if (!file) return;
    const char *phase=getenv("HOSTCOST_PHASE");
    char line[2048];
    int n=snprintf(line,sizeof(line),"%s\t%d\t%llu\t%llu\t%s\t%s\n",kind,pid,a,b,phase?phase:"make",detail);
    int fd=open(file,O_CREAT|O_APPEND|O_WRONLY,0600);
    if(fd<0 || n<=0 || (size_t)n>=sizeof(line) || write(fd,line,n)!=n) _exit(123);
    close(fd);
}
#ifdef PROBE
__attribute__((used)) static const char salt[] = PROBE;
__attribute__((constructor)) static void entered(void) {
    unsigned long long t=ns();
    rec("entry", getpid(),t,t,"-");
    if (getenv("HOSTCOST_EMPTY")) _exit(0);
}
#else
int main(int argc,char **argv) {
    const char *base=strrchr(argv[0],'/');
    base=base?base+1:argv[0];
    const char *kind,*exe,*detail;
    char **args;
    if(strcmp(base,"lang")==0) {
        kind="lang"; detail=argc>1?argv[1]:"none"; exe="_build/lang.real"; args=argv;
    } else if(strcmp(base,"swift-ld")==0) {
        kind="swiftld"; detail="ld"; exe=getenv("HOSTCOST_LD"); args=argv;
    } else {
        if(argc<3) return 120;
        kind=argv[1]; args=argv+2; exe=args[0]; detail=exe;
        if(strcmp(kind,"cc")==0 || strcmp(kind,"hostcc")==0 || strcmp(kind,"swift")==0) {
            int compile=0;
            for(int i=3;i<argc;i++) {
                if(strcmp(argv[i],"-o")==0 && i+1<argc) detail=argv[i+1];
                if(strcmp(argv[i],"-c")==0) compile=1;
            }
            if(strcmp(kind,"cc")==0) kind=compile?"guestcc":"guestld";
        } else if(strcmp(kind,"phase")==0) {
            detail=!strcmp(exe,"lang/test.sh")?(argc==4?"docs":"suite"):"roundtrip";
            setenv("HOSTCOST_PHASE",detail,1);
        } else if(strcmp(kind,"stamp")==0 && argc>=4) detail=argv[3];
    }
    pid_t pid; int status;
    if(!strcmp(kind,"native") && getenv("HOSTCOST_PAIR")) {
        setenv("HOSTCOST_EMPTY","1",1);
        unsigned long long start=ns();
        int e=posix_spawnp(&pid,exe,NULL,NULL,args,environ);
        if(e || waitpid(pid,&status,0)<0 || status!=0)return 124;
        rec("fresh",pid,start,ns(),detail);
        unsetenv("HOSTCOST_EMPTY");
    }
    unsigned long long a=ns();
    int e=posix_spawnp(&pid,exe,NULL,NULL,args,environ);
    if(e) {fprintf(stderr,"spawn %s: %s\n",exe,strerror(e)); return 121;}
    while(waitpid(pid,&status,0)<0) {if(errno!=EINTR)return 122;}
    rec(kind,pid,a,ns(),detail);
    return WIFEXITED(status)?WEXITSTATUS(status):128+WTERMSIG(status);
}
#endif
