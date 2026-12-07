import React from 'react';
import {
  AreaChart,
  Area,
  XAxis,
  YAxis,
  CartesianGrid,
  Tooltip,
  ResponsiveContainer,
} from 'recharts';

// Get resolved text color from theme
const getTextColor = (opacity = 1) => {
  if (typeof window === 'undefined') return `rgba(128, 128, 128, ${opacity})`;
  const style = getComputedStyle(document.documentElement);
  const bc = style.getPropertyValue('--bc').trim();
  if (bc) {
    return `oklch(${bc} / ${opacity})`;
  }
  return `rgba(128, 128, 128, ${opacity})`;
};

const getBaseColor = (opacity = 1) => {
  if (typeof window === 'undefined') return `rgba(255, 255, 255, ${opacity})`;
  const style = getComputedStyle(document.documentElement);
  const b1 = style.getPropertyValue('--b1').trim();
  if (b1) {
    return `oklch(${b1} / ${opacity})`;
  }
  return `rgba(255, 255, 255, ${opacity})`;
};

const formatCurrency = (value, currency, notation = 'standard') => {
  return new Intl.NumberFormat('en-US', {
    style: 'currency',
    currency,
    notation,
    minimumFractionDigits: 0,
    maximumFractionDigits: 0,
  }).format(value);
};

const CustomTooltip = ({ active, payload, label, currency }) => {
  if (active && payload && payload.length) {
    return (
      <div style={{
        backgroundColor: getBaseColor(),
        border: `1px solid ${getTextColor(0.2)}`,
        borderRadius: '8px',
        padding: '8px 12px',
        boxShadow: '0 4px 6px -1px rgb(0 0 0 / 0.1)',
      }}>
        <p style={{
          fontSize: '12px',
          color: getTextColor(0.6),
          marginBottom: '4px'
        }}>
          {label}
        </p>
        <p style={{
          fontSize: '14px',
          fontWeight: 600,
          color: getTextColor()
        }}>
          {formatCurrency(payload[0].value, currency)}
        </p>
      </div>
    );
  }
  return null;
};

export function CashTrendChart({ data, currency }) {
  if (!data || data.length === 0) {
    return (
      <div style={{
        height: '100%',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        color: getTextColor(0.3)
      }}>
        <p>No data available</p>
      </div>
    );
  }

  const textColor = getTextColor(0.5);
  const gridColor = getTextColor(0.1);

  return (
    <ResponsiveContainer width="100%" height="100%">
      <AreaChart
        data={data}
        margin={{ top: 10, right: 10, left: 0, bottom: 0 }}
      >
        <defs>
          <linearGradient id="cashGradient" x1="0" y1="0" x2="0" y2="1">
            <stop offset="5%" stopColor="oklch(70% 0.15 290)" stopOpacity={0.3} />
            <stop offset="95%" stopColor="oklch(70% 0.15 290)" stopOpacity={0} />
          </linearGradient>
        </defs>
        <CartesianGrid
          strokeDasharray="3 3"
          stroke={gridColor}
          vertical={false}
        />
        <XAxis
          dataKey="date"
          tick={{ fill: textColor, fontSize: 11 }}
          tickLine={false}
          axisLine={false}
          interval="preserveStartEnd"
        />
        <YAxis
          tick={{ fill: textColor, fontSize: 11 }}
          tickLine={false}
          axisLine={false}
          tickFormatter={(value) => formatCurrency(value, currency, 'compact')}
          width={50}
        />
        <Tooltip content={<CustomTooltip currency={currency} />} isAnimationActive={false} animationDuration={0} />
        <Area
          type="monotone"
          dataKey="balance"
          stroke="oklch(70% 0.15 290)"
          strokeWidth={2}
          fill="url(#cashGradient)"
          isAnimationActive={false}
          animationDuration={0}
        />
      </AreaChart>
    </ResponsiveContainer>
  );
}
