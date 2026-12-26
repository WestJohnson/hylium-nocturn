#import "Board.h"
#import "Usage.h"
#import "Limits.h"
#import "CodexPlan.h"
#import "Daily.h"

BOOL fetchPlan(NSInteger provider,NSString *home,time_t now,I out[6]) {
    LimitSample sample[2]={{-1,0,0},{-1,0,0}};
    BOOL ok=provider ? read_claude_plan(home,now,sample) : read_codex_plan(home,now,sample);
    for (int i=0;i<2;i++) {
        out[3*i]=ok ? sample[i].basis_points : -1;
        out[3*i+1]=ok ? sample[i].captured : 0;
        out[3*i+2]=ok ? sample[i].reset : 0;
    }
    return ok;
}
NSData *readAccount(NSString *home,time_t now) {
    I values[AccountLength]={0};
    for (int i=0;i<4;i++) values[i*3]=-1;
    read_daily(home,now,values+DailyStart); checked();
    values[Partial]=daily_partial();
    return [NSData dataWithBytes:values length:sizeof values];
}
// Only used by the explicit diagnostic. The GUI always fetches asynchronously.
NSData *readWithPlans(NSString *home,time_t now) {
    NSMutableData *data=[readAccount(home,now) mutableCopy];
    I *values=data.mutableBytes;
    for (int i=0;i<2;i++) values[PlanStatus+i]=fetchPlan(i,home,time(NULL),values+6*i)?Reported:Failed;
    return data;
}
