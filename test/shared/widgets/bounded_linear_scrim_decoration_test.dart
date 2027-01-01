import 'package:animewitcher/shared/widgets/bounded_linear_scrim_decoration.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('unproven gradient or device density retains complete stock draw', (tester) async {
    const colors=[Colors.transparent,Colors.transparent,Colors.red];
    const stops=[0.0,.5,1.0];
    const supported=LinearGradient(begin:Alignment.topCenter,end:Alignment.bottomCenter,colors:colors,stops:stops);
    const fixtures=[
      (LinearGradient(begin:Alignment.topCenter,end:Alignment.bottomCenter,colors:colors,stops:stops,tileMode:TileMode.repeated),2.5),
      (LinearGradient(begin:Alignment.topCenter,end:Alignment.bottomCenter,colors:colors,stops:stops,transform:GradientRotation(.3)),1.25),
      (LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:colors,stops:stops),2.0),
      (LinearGradient(begin:Alignment.topCenter,end:Alignment.bottomCenter,colors:[Colors.black,Colors.transparent,Colors.red],stops:stops),1.0),
      (LinearGradient(begin:Alignment.topCenter,end:Alignment.bottomCenter,colors:colors),1.0),
      (supported,null),
    ];
    const rect=Rect.fromLTWH(4.25,5.75,393.2,221.175);
    for(final (gradient,dpr) in fixtures) {
      final config=ImageConfiguration(size:rect.size,devicePixelRatio:dpr,textDirection:TextDirection.rtl);
      final painters=[BoundedLinearScrimDecoration(gradient).createBoxPainter(),BoxDecoration(gradient:gradient).createBoxPainter()];
      final commands=<(Rect,BlendMode,bool,PaintingStyle)>[];
      try {
        for(final painter in painters) {
          final canvas=TestRecordingCanvas();
          painter.paint(canvas,rect.topLeft,config);
          final draw=canvas.invocations.map((i)=>i.invocation).where((i)=>i.memberName==#drawRect).single;
          final paint=draw.positionalArguments[1] as Paint;
          commands.add((draw.positionalArguments[0] as Rect,paint.blendMode,paint.isAntiAlias,paint.style));
          expect(canvas.invocations.where((i)=>i.invocation.memberName==#saveLayer),isEmpty);
        }
        expect(commands.first,commands.last);
        expect(commands.first.$1,rect);
      } finally {for(final painter in painters){painter.dispose();}}
    }
  });
}
