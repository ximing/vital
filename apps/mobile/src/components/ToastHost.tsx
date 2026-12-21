import { useEffect, useMemo, useState } from 'react';
import { ActivityIndicator, Animated, Pressable, StyleSheet, Text, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { usePathname } from 'expo-router';
import { CheckCircle2, CircleAlert } from 'lucide-react-native';
import { onAuthCleared } from '../lib/token-store';
import { useTheme } from '../theme/use-theme';
import { Icon } from '../ui/icon';
import type { Theme } from '@vital/tokens';
import { Button } from './Button';
import { bindToastHost, toast, UNDO_MS, type ToastItem } from './toast';

export function ToastHost({ inSheet = false }: { inSheet?: boolean }) {
  const t = useTheme();
  const styles = useMemo(() => createStyles(t), [t]);
  const insets = useSafeAreaInsets();
  const pathname = usePathname();
  const [item, setItem] = useState<ToastItem | null>(null);
  const opacity = useMemo(() => new Animated.Value(0), []);

  useEffect(() => {
    return bindToastHost({
      show: (next) => {
        setItem(next);
      },
      clear: () => {
        setItem(null);
      },
    });
  }, []);

  useEffect(() => onAuthCleared(() => toast.clear()), []);

  useEffect(() => {
    if (item === null) {
      opacity.setValue(0);
      return;
    }
    let cancelled = false;
    Animated.timing(opacity, {
      toValue: 1,
      duration: t.motion.inMs,
      useNativeDriver: true,
    }).start();
    if (item.tone === 'pending') return () => opacity.stopAnimation();
    const duration = item.durationMs ?? (item.action ? UNDO_MS : 3000);
    const id = setTimeout(() => {
      if (cancelled) return;
      Animated.timing(opacity, {
        toValue: 0,
        duration: t.motion.outMs,
        useNativeDriver: true,
      }).start(({ finished }) => {
        if (finished && !cancelled) toast.clear(item);
      });
    }, duration);
    return () => {
      cancelled = true;
      clearTimeout(id);
      opacity.stopAnimation();
    };
  }, [item, opacity, t.motion.inMs, t.motion.outMs]);

  if (item === null) return null;

  // Leave the tabs and the round create button tappable during the undo window.
  const besideFab = !inSheet && (pathname === '/' || pathname === '/todos');
  const bottom = besideFab
    ? t.space[12] + Math.max(insets.bottom, t.space[5]) + t.space[5]
    : (inSheet ? 0 : insets.bottom) + t.space[4];
  const right = besideFab ? t.space[5] + t.space[14] + t.space[3] : t.space[4];
  const error = item.tone === 'error';
  return (
    <View pointerEvents="box-none" style={styles.layer}>
      <Animated.View
        accessibilityLiveRegion={error ? 'assertive' : 'polite'}
        accessibilityRole={error ? 'alert' : 'summary'}
        style={[styles.toast, { bottom, right, opacity }]}
      >
        {item.tone === 'pending' ? (
          <ActivityIndicator size="small" color={t.accentPrimary} />
        ) : item.tone ? (
          <Icon
            icon={error ? CircleAlert : CheckCircle2}
            color={error ? t.danger : t.statusDone}
            size={20}
          />
        ) : null}
        <Pressable style={styles.body} onPress={() => toast.clear(item)}>
          <Text style={[styles.message, item.tone && styles.status, error && styles.error]}>
            {item.message}
          </Text>
          {item.detail ? (
            <Text style={styles.detail} numberOfLines={error ? 2 : 1}>
              {item.detail}
            </Text>
          ) : null}
        </Pressable>
        {item.action ? (
          <Button
            variant={item.tone ? 'ghost' : 'quiet'}
            size={item.tone ? 'sm' : 'md'}
            onPress={() => {
              toast.clear(item);
              item.action?.onPress();
            }}
          >
            {item.action.label}
          </Button>
        ) : null}
      </Animated.View>
    </View>
  );
}

const createStyles = (t: Theme) =>
  StyleSheet.create({
    layer: {
      ...StyleSheet.absoluteFillObject,
      zIndex: t.z.toast,
    },
    toast: {
      position: 'absolute',
      left: t.space[4],
      minHeight: t.controlHProminent,
      borderRadius: t.radius.lg,
      backgroundColor: t.bgElevated,
      paddingHorizontal: t.space[3],
      paddingVertical: t.space[3],
      flexDirection: 'row',
      alignItems: 'center',
      gap: t.space[2],
      shadowColor: t.fgPrimary,
      shadowOpacity: t.scheme === 'dark' ? 0.42 : 0.18,
      shadowRadius: t.space[5],
      shadowOffset: { width: 0, height: t.space[4] },
      elevation: t.space[2],
    },
    body: { flex: 1, minWidth: 0 },
    message: { fontSize: t.type.meta.fontSize, color: t.fgPrimary },
    status: { fontWeight: '600' },
    error: { color: t.danger },
    detail: { ...t.type.caption, color: t.textSecondary, marginTop: 2 },
  });
