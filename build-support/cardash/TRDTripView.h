@interface TRDTripView:UIView
@property UILabel *title,*note,*state;
@property NSArray *cells,*values;
@property UIButton *run,*reset,*pause,*close;
@property NSArray *tripTabs;
@property (nonatomic) NSInteger activeTabIndex;
-(void)setActiveTabIndex:(NSInteger)idx;
@end
@implementation TRDTripView
-(id)init{
 if((self=[super init])){
  self.backgroundColor=[UIColor colorWithWhite:.035 alpha:1];
  self.layer.cornerRadius=10;
  self.layer.borderWidth=1;
  self.layer.borderColor=[TRDAccent()colorWithAlphaComponent:.35].CGColor;
  self.title=[UILabel new];
  self.title.text=@"TRIP A / GPS";
  self.title.font=[UIFont boldSystemFontOfSize:24];
  self.title.textColor=TRDAccent();
  [self addSubview:self.title];
  
  NSMutableArray *tabs=[NSMutableArray array];
  NSArray *tabNames=@[@"TRIP A",@"TRIP B",@"TRIP C"];
  for(NSInteger i=0;i<3;i++){
   UIButton *tb=[UIButton buttonWithType:UIButtonTypeCustom];
   tb.tag=i;
   [tb setTitle:tabNames[i] forState:0];
   tb.titleLabel.font=[UIFont boldSystemFontOfSize:14];
   tb.layer.cornerRadius=6;
   tb.layer.borderWidth=1;
   [self addSubview:tb];
   [tabs addObject:tb];
  }
  self.tripTabs=tabs;
  
  self.note=[UILabel new];
  self.note.text=@"TRIP A (Tank / Daily) • PAUSE holds until START • RESET clears Trip A";
  self.note.numberOfLines=2;
  self.note.font=[UIFont systemFontOfSize:13];
  self.note.textColor=[UIColor lightGrayColor];
  [self addSubview:self.note];
  self.state=[UILabel new];
  self.state.font=[UIFont boldSystemFontOfSize:13];
  self.state.textColor=TRDAccent();
  [self addSubview:self.state];
  NSMutableArray *cells=[NSMutableArray array],*values=[NSMutableArray array];
  for(NSString *name in @[@"DISTANCE / km",@"MOVING TIME",@"AVERAGE / km/h",@"MAXIMUM / km/h"]){
   UIView *cell=[UIView new];
   cell.backgroundColor=[UIColor colorWithWhite:.065 alpha:1];
   cell.layer.cornerRadius=7;
   UILabel *label=[UILabel new];
   label.tag=1;
   label.text=name;
   label.font=[UIFont boldSystemFontOfSize:12];
   label.textColor=[UIColor lightGrayColor];
   [cell addSubview:label];
   UILabel *value=[UILabel new];
   value.font=[UIFont fontWithName:@"HelveticaNeue-CondensedBold" size:54];
   value.textColor=[UIColor whiteColor];
   value.adjustsFontSizeToFitWidth=YES;
   [cell addSubview:value];
   [self addSubview:cell];
   [cells addObject:cell];
   [values addObject:value];
  }
  self.cells=cells;
  self.values=values;
  NSMutableArray *buttons=[NSMutableArray array];
  for(NSString *name in @[@"START",@"RESET",@"PAUSE",@"‹ HOME"]){
   UIButton *b=[UIButton buttonWithType:UIButtonTypeCustom];
   [b setTitle:name forState:0];
   b.titleLabel.font=[UIFont boldSystemFontOfSize:17];
   b.backgroundColor=[TRDAccent()colorWithAlphaComponent:.12];
   b.layer.cornerRadius=7;
   b.layer.borderWidth=1;
   b.layer.borderColor=[TRDAccent()colorWithAlphaComponent:.4].CGColor;
   [self addSubview:b];
   [buttons addObject:b];
  }
  self.run=buttons[0];
  self.reset=buttons[1];
  self.pause=buttons[2];
  self.close=buttons[3];
  [self setActiveTabIndex:0];
 }
 return self;
}
-(void)setActiveTabIndex:(NSInteger)idx{
 _activeTabIndex=idx;
 UIColor *accent=TRDAccent();
 for(NSInteger i=0;i<3;i++){
  UIButton *tab=self.tripTabs[i];
  BOOL sel=(i==idx);
  tab.backgroundColor=sel?[accent colorWithAlphaComponent:.28]:[UIColor colorWithWhite:.08 alpha:1];
  tab.layer.borderColor=(sel?accent:[UIColor colorWithWhite:.22 alpha:1]).CGColor;
  [tab setTitleColor:(sel?[UIColor whiteColor]:[UIColor colorWithWhite:.65 alpha:1]) forState:UIControlStateNormal];
 }
}
-(void)layoutSubviews{
 CGFloat w=self.bounds.size.width,h=self.bounds.size.height;
 self.title.frame=CGRectMake(20,14,210,34);
 CGFloat tabW=86,tabH=34,gap=8;
 CGFloat startX=w-20-(3*tabW+2*gap);
 for(NSInteger i=0;i<3;i++){
  UIButton *tab=self.tripTabs[i];
  tab.frame=CGRectMake(startX+i*(tabW+gap),14,tabW,tabH);
 }
 self.note.frame=CGRectMake(20,51,w-40,36);
 self.state.frame=CGRectMake(20,89,w-40,22);
 CGFloat cw=(w-52)/2,ch=(h-208)/2;
 for(NSUInteger i=0;i<4;i++){
  UIView *cell=self.cells[i];
  cell.frame=CGRectMake(20+(i%2)*(cw+12),121+(i/2)*(ch+10),cw,ch);
  [cell viewWithTag:1].frame=CGRectMake(16,9,cw-32,20);
  ((UILabel *)self.values[i]).frame=CGRectMake(16,32,cw-32,MAX(34,ch-39));
 }
 CGFloat bw=(w-64)/4;
 NSArray *buttons=@[self.run,self.reset,self.pause,self.close];
 for(NSUInteger i=0;i<4;i++)((UIButton *)buttons[i]).frame=CGRectMake(20+i*(bw+8),h-59,bw,43);
}
@end
