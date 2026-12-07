// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import React from 'react';
import { createRoot } from 'react-dom/client';
import { CashTrendChart, CashFlowChart, ExpenseBreakdownChart } from '../components/charts/index.jsx';

const chartComponents = {
  'cash-trend': CashTrendChart,
  'cash-flow': CashFlowChart,
  'expense-breakdown': ExpenseBreakdownChart,
};

const RechartsChart = {
  mounted() {
    this.root = createRoot(this.el);
    this.renderChart();

    this.handleEvent("update-chart-data", ({ id, data }) => {
      if (id === this.el.id) {
        this.renderChartWithData(data);
      }
    });
  },

  destroyed() {
    if (this.root) {
      this.root.unmount();
    }
  },

  renderChart() {
    const chartType = this.el.dataset.chartType;
    const dataStr = this.el.dataset.chartData;

    if (!chartType || !dataStr) {
      return;
    }

    try {
      const data = JSON.parse(dataStr);
      this.renderChartWithData(data);
    } catch (e) {
      console.error('Failed to parse chart data:', e);
    }
  },

  renderChartWithData(data) {
    const chartType = this.el.dataset.chartType;
    const currency = this.el.dataset.chartCurrency;
    const ChartComponent = chartComponents[chartType];

    if (ChartComponent) {
      this.root.render(
        React.createElement(ChartComponent, { data, currency })
      );
    } else {
      console.warn(`Unknown chart type: ${chartType}`);
    }
  }
};

export default RechartsChart;
