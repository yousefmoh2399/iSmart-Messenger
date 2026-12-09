import 'package:flutter/material.dart';

class AppPageRoute<T> extends PageRouteBuilder<T> {
  AppPageRoute({
    required Widget page,
    bool reduceMotion = false,
    super.settings,
  }) : super(
         pageBuilder: (_, __, ___) => page,
         transitionDuration: reduceMotion
             ? Duration.zero
             : const Duration(milliseconds: 235),
         reverseTransitionDuration: reduceMotion
             ? Duration.zero
             : const Duration(milliseconds: 195),
         transitionsBuilder: (context, animation, _, child) {
           if (reduceMotion) return child;
           final motion = CurveTween(
             curve: Curves.easeOutCubic,
           ).animate(animation);
           return SlideTransition(
             textDirection: Directionality.of(context),
             position: Tween(
               begin: const Offset(0.12, 0),
               end: Offset.zero,
             ).animate(motion),
             child: FadeTransition(
               opacity: Tween(begin: 0.82, end: 1.0).animate(motion),
               child: child,
             ),
           );
         },
       );
}
