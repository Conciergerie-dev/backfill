import React from 'react';
import {
  BarChart,
  Bar,
  XAxis,
  YAxis,
  CartesianGrid,
  Tooltip,
  ResponsiveContainer,
  Legend,
  ReferenceLine,
} from 'recharts';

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

const CustomTooltip = ({ active, payload, label, currency }) => {
  if (active && payload && payload.length) {
    const inflow = payload.find(p => p.dataKey === 'inflow')?.value || 0;
    const outflow = payload.find(p => p.dataKey === 'outflow')?.value || 0;
    const net = inflow - outflow;

    return (
      <div style={{
        backgroundColor: getBaseColor(),
        border: `1px solid ${getTextColor(0.2)}`,
        borderRadius: '8px',
        padding: '12px 16px',
        boxShadow: '0 4px 6px -1px rgb(0 0 0 / 0.1)',
      }}>
        <p style={{
          fontSize: '13px',
          fontWeight: 600,
          color: getTextColor(),
          marginBottom: '8px'
        }}>
          {label}
        </p>
        <div style={{ display: 'flex', flexDirection: 'column', gap: '4px' }}>
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: '24px' }}>
            <span style={{ fontSize: '12px', color: 'oklch(65% 0.18 145)' }}>Money In</span>
            <span style={{ fontSize: '12px', fontWeight: 500, color: getTextColor() }}>
              {formatCurrency(inflow, currency)}
            </span>
          </div>
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: '24px' }}>
            <span style={{ fontSize: '12px', color: 'oklch(65% 0.15 25)' }}>Money Out</span>
            <span style={{ fontSize: '12px', fontWeight: 500, color: getTextColor() }}>
              {formatCurrency(outflow, currency)}
            </span>
          </div>
          <div style={{
            display: 'flex',
            justifyContent: 'space-between',
            gap: '24px',
            borderTop: `1px solid ${getTextColor(0.1)}`,
            paddingTop: '4px',
            marginTop: '4px'
          }}>
            <span style={{ fontSize: '12px', color: getTextColor(0.7) }}>Net</span>
            <span style={{
              fontSize: '12px',
              fontWeight: 600,
              color: net >= 0 ? 'oklch(65% 0.18 145)' : 'oklch(65% 0.22 25)'
            }}>
              {formatCurrency(net, currency)}
            </span>
          </div>
        </div>
      </div>
    );
  }
  return null;
};

const CustomLegend = ({ payload }) => {
  return (
    <div style={{
      display: 'flex',
      justifyContent: 'center',
      gap: '24px',
      marginTop: '8px'
    }}>
      {payload.map((entry, index) => (
        <div key={index} style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
          <div style={{
            width: '12px',
            height: '12px',
            borderRadius: '2px',
            backgroundColor: entry.color
          }} />
          <span style={{
            fontSize: '12px',
            color: getTextColor(0.7)
          }}>
            {entry.value}
          </span>
        </div>
      ))}
    </div>
  );
};

export function CashFlowChart({ data, currency }) {
  if (!data || data.length === 0) {
    return (
      <div style={{
        height: '100%',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        color: getTextColor(0.3)
      }}>
        <p>No cash flow data available</p>
      </div>
    );
  }

  const textColor = getTextColor(0.5);
  const gridColor = getTextColor(0.1);
  const refLineColor = getTextColor(0.2);

  return (
    <ResponsiveContainer width="100%" height="100%">
      <BarChart
        data={data}
        margin={{ top: 20, right: 20, left: 0, bottom: 5 }}
        barGap={2}
      >
        <CartesianGrid
          strokeDasharray="3 3"
          stroke={gridColor}
          vertical={false}
        />
        <XAxis
          dataKey="period"
          tick={{ fill: textColor, fontSize: 12 }}
          tickLine={false}
          axisLine={false}
        />
        <YAxis
          tick={{ fill: textColor, fontSize: 11 }}
          tickLine={false}
          axisLine={false}
          tickFormatter={(value) => formatCurrency(value, currency, 'compact')}
          width={50}
        />
        <Tooltip content={<CustomTooltip currency={currency} />} isAnimationActive={false} animationDuration={0} />
        <Legend content={<CustomLegend />} />
        <ReferenceLine y={0} stroke={refLineColor} />
        <Bar
          dataKey="inflow"
          name="Money In"
          fill="oklch(65% 0.18 145)"
          radius={[4, 4, 0, 0]}
          maxBarSize={40}
          isAnimationActive={false}
          animationDuration={0}
        />
        <Bar
          dataKey="outflow"
          name="Money Out"
          fill="oklch(55% 0.12 250)"
          radius={[4, 4, 0, 0]}
          maxBarSize={40}
          isAnimationActive={false}
          animationDuration={0}
        />
      </BarChart>
    </ResponsiveContainer>
  );
}
