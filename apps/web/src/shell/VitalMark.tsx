import type { SVGProps } from 'react';

export function VitalMark(props: SVGProps<SVGSVGElement>) {
  return (
    <svg
      xmlns="http://www.w3.org/2000/svg"
      viewBox="0 0 32 32"
      fill="none"
      aria-hidden="true"
      {...props}
    >
      <image href="/favicon.png?v=0.34.6" width="32" height="32" />
    </svg>
  );
}
