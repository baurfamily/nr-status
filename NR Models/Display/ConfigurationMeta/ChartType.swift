//
//  ChartType.swift
//  NR Status
//
//  Created by Eric Baur on 3/4/25.
//

import AppIntents
import SwiftUI

enum ChartType : String, CaseIterable, AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Chart Type"
    
    static var caseDisplayRepresentations: [ChartType : DisplayRepresentation]  = [
        .bar: .init(stringLiteral: "Bar"),
        .billboard: .init(stringLiteral: "Billboard"),
        .line: .init(stringLiteral: "Line"),
        .plot: .init(stringLiteral: "Plot"),
        .pie: .init(stringLiteral: "Pie"),
        .table: .init(stringLiteral: "Table")
    ]
    
    case line, billboard, plot, pie, bar, table
    
    // want to refactor this to look at chart properties more deeply
    // for example, plot should only be used if there are at least two numeric fields
    static func cases(for resultContainer: NrdbResultContainer) -> [ChartType] {
        cases(for: resultContainer.chartShape)
    }

    static func cases(for shape: ChartShape) -> [ChartType] {
        if shape.isSQL {
            if shape.fieldCount > 8 { return [.table] }
            var types: [ChartType] = [.table]
            let numbers = shape.numberFieldCount
            if shape.rowCount <= 1_000,
               shape.isTimeseries || shape.isEvents,
               numbers > 0 {
                types.insert(.line, at: 0)
            }
            if numbers >= 2 { types.insert(.plot, at: min(1, types.count)) }
            if numbers > 0, shape.rowCount <= 1_000 {
                types.append(.bar)
                if shape.isFaceted || shape.isMultiFaceted { types.append(.pie) }
                if shape.rowCount <= 20 { types.append(.billboard) }
            }
            return types
        } else if shape.prefersTable {
            return [ .table ]
        } else if shape.isTimeseries {
            return [ .line, .table, .plot, .bar ]
        } else if shape.isEvents {
            return [ .table, .line, .plot ]
        } else if shape.isComparable {
            return [ .billboard, .line, .table ]
        } else {
            return [ .billboard, .plot, .bar, .pie, .table ]
        }
    }
    
    var shortcut: KeyboardShortcut {
        switch(self) {
        case .bar: return .init( "b", modifiers: [.command, .option] )
        case .billboard: return .init( "b", modifiers: [.command, .shift, .option] )
        case .line: return .init( "l", modifiers: [.command, .option] )
        case .pie: return .init( "p", modifiers: [.command, .option] )
        case .table: return .init( "t", modifiers: [.command, .option] )
        case .plot: return .init( "p", modifiers: [.command, .shift, .option] )
        }
    }

    var systemImage: String {
        switch self {
        case .line: "chart.xyaxis.line"
        case .billboard: "number.square"
        case .plot: "chart.dots.scatter"
        case .pie: "chart.pie"
        case .bar: "chart.bar"
        case .table: "tablecells"
        }
    }
    
    func isSupported(for resultContainer: NrdbResultContainer) -> Bool {
        return ChartType.cases(for: resultContainer).contains(self)
    }
}
