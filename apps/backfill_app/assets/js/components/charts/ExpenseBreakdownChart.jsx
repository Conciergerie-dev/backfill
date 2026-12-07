import React from 'react';
import {
  BarChart,
  Bar,
  XAxis,
  YAxis,
  Tooltip,
  ResponsiveContainer,
  Cell,
} from 'recharts';

const COLORS = [
  'oklch(70% 0.15 290)',  // Purple
  'oklch(65% 0.18 145)',  // Green
  'oklch(70% 0.15 240)',  // Blue
  'oklch(70% 0.16 70)',   // Yellow
  'oklch(65% 0.22 25)',   // Red
  'oklch(60% 0.12 200)',  // Teal
  'oklch(65% 0.15 30)',   // Orange
  'oklch(55% 0.10 280)',  // Muted purple
];

const formatCurrency = (value, currency, notation = 'standard') => {
  return new Intl.NumberFormat('en-US', {
    style: 'currency',
    currency,
    notation,
    minimumFractionDigits: 0,
    maximumFractionDigits: 0,
  }).format(value);
};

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

const CustomTooltip = ({ active, payload, currency }) => {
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
          {payload[0].payload.category}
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

export function ExpenseBreakdownChart({ data, currency }) {
  if (!data || data.length === 0) {
    return (
      <div style={{
        height: '100%',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        color: getTextColor(0.3)
      }}>
        <p>No expense data available</p>
      </div>
    );
  }

  // Sort by amount descending and take top 8
  const sortedData = [...data]
    .sort((a, b) => b.amount - a.amount)
    .slice(0, 8);

  // Truncate long category names
  const truncatedData = sortedData.map(item => ({
    ...item,
    displayCategory: item.category.length > 20
      ? item.category.substring(0, 18) + '...'
      : item.category
  }));

  const textColor = getTextColor(0.5);
  const labelColor = getTextColor(0.7);
  const cursorColor = getTextColor(0.05);

  return (
    <ResponsiveContainer width="100%" height="100%">
      <BarChart
        data={truncatedData}
        layout="vertical"
        margin={{ top: 5, right: 30, left: 10, bottom: 5 }}
      >
        <XAxis
          type="number"
          tick={{ fill: textColor, fontSize: 11 }}
          tickLine={false}
          axisLine={false}
          tickFormatter={(value) => formatCurrency(value, currency, 'compact')}
        />
        <YAxis
          type="category"
          dataKey="displayCategory"
          tick={{ fill: labelColor, fontSize: 12 }}
          tickLine={false}
          axisLine={false}
          width={120}
        />
        <Tooltip
          content={<CustomTooltip currency={currency} />}
          cursor={{ fill: cursorColor }}
          isAnimationActive={false}
          animationDuration={0}
        />
        <Bar
          dataKey="amount"
          radius={[0, 4, 4, 0]}
          maxBarSize={24}
          isAnimationActive={false}
          animationDuration={0}
        >
          {truncatedData.map((entry, index) => (
            <Cell key={`cell-${index}`} fill={COLORS[index % COLORS.length]} />
          ))}
        </Bar>
      </BarChart>
    </ResponsiveContainer>
  );
}
